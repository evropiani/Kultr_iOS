#!/usr/bin/env python3
"""
Builds the AltStore / SideStore source with every evropiani iOS app and puts
it into the source gist.

Run at the end of each app's release (the app's own workflow downloads this
file from Kultr_iOS), and by .github/workflows/source.yml on a timer and by
hand. For each app it takes
the newest release (the newest test release when an app has no other), the
store page from the app's own repository (.github/source/<app>.json), and the
build number, minimum iOS and permissions from the .ipa itself: AltStore
refuses to install an app whose permissions the source doesn't list. An .ipa
the gist already describes (same address and size) isn't downloaded again. Older
versions already in the gist stay below the new one, and so does the gist's
news. The gist is only written when something changed.

Environment:
  GITHUB_TOKEN  reads the releases and the store pages
  GIST_TOKEN    may edit the gist; without it nothing is written to the gist
  GIST_ID       the gist's id
  SOURCE_FILE   the source's file name in the gist
  CACHE_FILE    optional: what was read from each .ipa, kept between runs
  OUTPUT        optional: also write the source to this file
  WEBSITE_TOKEN optional: may start the website's deploy (Actions write on
                evropiani/Website). The website serves a copy of the source,
                so after the gist changes its deploy is started at once.
  WEBSITE_ALWAYS optional: start the website's deploy even when the gist
                didn't change (a run by hand brings both in line)
"""

import json
import os
import plistlib
import re
import struct
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zipfile

OWNER = "evropiani"

SOURCE = {
    "name": "evropiani",
    "identifier": "app.evropiani.source",
    "subtitle": "Apps by evropiani",
    "description": "Free and open-source apps by evropiani: Kultr, Kinema, KTube, KultrDL, KSocial and Klean. New versions show up here on their own, a few minutes after each release.",
    "iconURL": "https://avatars.githubusercontent.com/u/298600384?s=400&u=656eb8517fd11a6963f6468a6d8c8eaaf5a2a95a&v=4",
    "website": "https://evropiani.com",
    "tintColor": "#C2410C",
}

# FlareStore's own part of the source ("expanded", format 2; AltStore and
# SideStore skip it): the colours of the source's pages there, and the round
# link buttons under its address. FlareStore takes the accent from here, not
# from tintColor, so the two can differ: AltStore and SideStore draw tintColor
# on white in light mode. A button's icon is an SF Symbol name or a picture's
# address; FlareStore caches pictures by address, so a new picture gets a new
# file name (docs/source/ in Kultr_iOS).
EXPANDED = {
    "formatVersion": 2,
    "theme": {
        "appearance": "dark",
        "background": "#000000",
        "surface": "#0C0C0C",
        "elevated": "#161616",
        "accent": "#E8590C",
        "secondaryAccent": "#FF7A3D",
        "border": "#FF7A3D",
        "borderOpacity": 0.36,
        "grid": False,
    },
    "buttons": [
        {"title": "Website", "url": "https://evropiani.com", "icon": "globe", "color": "#FF7A3D"},
        {"title": "Discord", "url": "https://discord.com/users/319246364246540288",
         "icon": "https://raw.githubusercontent.com/evropiani/Kultr_iOS/main/docs/source/discord-ember.png",
         "color": "#FF7A3D"},
    ],
}

# The apps, in the order the source lists them.
APPS = [
    {"repo": "Kultr_iOS", "name": "Kultr", "bundle": "app.kultr.ios", "details": ".github/source/kultr.json", "category": "entertainment"},
    {"repo": "Kinema", "name": "Kinema", "bundle": "app.kinema.ios", "details": ".github/source/kinema.json", "category": "entertainment"},
    {"repo": "KTube", "name": "KTube", "bundle": "app.ktube.ios", "details": ".github/source/ktube.json", "category": "entertainment"},
    {"repo": "KultrDL_iOS", "name": "KultrDL", "bundle": "app.kultr.dl", "details": ".github/source/kultrdl.json", "category": "entertainment"},
    {"repo": "KSocial", "name": "KSocial", "bundle": "app.ksocial.ios", "details": ".github/source/ksocial.json", "category": "social"},
    {"repo": "Klean", "name": "Klean", "bundle": "com.evropiani.klean", "details": ".github/source/klean.json", "category": "photo-video"},
]

# Shown on the source's About page in AltStore (and SideStore 0.6 and later), in
# this order. Without this list AltStore features the first five apps.
FEATURED = ["app.kultr.ios", "app.kinema.ios"]

KEEP_VERSIONS = 10
APP_ORDER = ["name", "bundleIdentifier", "developerName", "subtitle", "localizedDescription", "iconURL",
             "tintColor", "category", "screenshots", "screenshotURLs", "versions", "appPermissions"]


def request(url, token="", accept="application/vnd.github+json", method="GET", body=None):
    req = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode())
    req.add_header("Accept", accept)
    req.add_header("User-Agent", "evropiani-source")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if body is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=120) as response:
        return response.read()


def github(path):
    return json.loads(request(f"https://api.github.com/{path}", os.environ.get("GITHUB_TOKEN", "")))


def latest_release(repo):
    """The newest release with an .ipa; a test release only when there is nothing else."""
    releases = [r for r in github(f"repos/{OWNER}/{repo}/releases?per_page=30") if not r.get("draft")]
    with_ipa = [r for r in releases if any(a["name"].endswith(".ipa") for a in r.get("assets", []))]
    try:
        latest = github(f"repos/{OWNER}/{repo}/releases/latest")
        if any(a["name"].endswith(".ipa") for a in latest.get("assets", [])):
            return latest
    except urllib.error.HTTPError:
        pass
    stable = [r for r in with_ipa if not r.get("prerelease")]
    return (stable or with_ipa or [None])[0]


def file_from_repo(repo, path):
    meta = github(f"repos/{OWNER}/{repo}")
    raw = request(f"https://api.github.com/repos/{OWNER}/{repo}/contents/{path}?ref={meta['default_branch']}",
                  os.environ.get("GITHUB_TOKEN", ""), accept="application/vnd.github.raw+json")
    return raw.decode("utf-8")


def release_notes(repo, release, version):
    """The release notes as AltStore shows them: plain text, up to the install part."""
    try:
        text = file_from_repo(repo, f".github/release-notes/v{version}.md")
    except urllib.error.HTTPError:
        text = release.get("body") or ""
    text = re.split(r"^## Install|^\*\*This \.ipa is not signed", text, maxsplit=1, flags=re.M)[0]
    lines = []
    for line in text.splitlines():
        if line.startswith("#"):
            continue
        line = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1 (\2)", line)
        line = line.replace("**", "").replace("`", "")
        line = re.sub(r"^(\s*)- ", r"\1• ", line)
        lines.append(line.rstrip())
    return re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()


def code_signature_entitlements(binary):
    found = {}
    for match in re.finditer(rb"\xfa\xde\x71\x71", binary):
        start = match.start()
        length = struct.unpack(">I", binary[start + 4:start + 8])[0]
        blob = binary[start + 8:start + length]
        if blob.lstrip().startswith(b"<?xml"):
            try:
                found.update(plistlib.loads(blob))
            except Exception:
                pass
    return found


def read_ipa(path):
    """Bundle id, build, minimum iOS and permissions of the app and its extensions."""
    with zipfile.ZipFile(path) as ipa:
        names = set(ipa.namelist())
        plists = sorted(n for n in names if re.fullmatch(r"Payload/[^/]+\.app(/PlugIns/[^/]+\.appex)?/Info\.plist", n))
        entitlements, privacy, main = set(), {}, None
        for name in plists:
            info = plistlib.loads(ipa.read(name))
            if main is None:
                main = info
            for key, value in info.items():
                if key.startswith("NS") and key.endswith("UsageDescription"):
                    privacy.setdefault(key, value)
            executable = name.rsplit("/", 1)[0] + "/" + info.get("CFBundleExecutable", "")
            if executable in names:
                entitlements.update(code_signature_entitlements(ipa.read(executable)))
    entitlements -= {"application-identifier", "com.apple.developer.team-identifier", "get-task-allow"}
    return {
        "bundleIdentifier": main["CFBundleIdentifier"],
        "version": main.get("CFBundleShortVersionString"),
        "buildVersion": str(main.get("CFBundleVersion", "")),
        "minOSVersion": main.get("MinimumOSVersion"),
        "appPermissions": {"entitlements": sorted(entitlements), "privacy": dict(sorted(privacy.items()))},
    }


def ipa_info(asset, cache):
    key = str(asset["id"])
    if key not in cache:
        with tempfile.NamedTemporaryFile(suffix=".ipa") as tmp:
            tmp.write(request(asset["browser_download_url"], accept="application/octet-stream"))
            tmp.flush()
            cache[key] = read_ipa(tmp.name)
    return cache[key]


def known_from_gist(old, asset):
    """What the gist already says about this exact .ipa (same address and size), if anything."""
    versions = old.get("versions") or []
    newest = versions[0] if versions and isinstance(versions[0], dict) else {}
    if (newest.get("downloadURL") == asset["browser_download_url"] and newest.get("size") == asset["size"]
            and newest.get("buildVersion") and isinstance(old.get("appPermissions"), dict)):
        return {
            "bundleIdentifier": old.get("bundleIdentifier"),
            "version": newest.get("version"),
            "buildVersion": newest["buildVersion"],
            "minOSVersion": newest.get("minOSVersion"),
            "appPermissions": old["appPermissions"],
        }
    return None


def build_app(app, old_apps, cache):
    release = latest_release(app["repo"])
    if release is None:
        print(f"{app['name']}: no release with an .ipa yet, left out.")
        return None
    asset = next(a for a in release["assets"] if a["name"].endswith(".ipa"))
    old = old_apps.get(app["bundle"], {})
    info = None if str(asset["id"]) in cache else known_from_gist(old, asset)
    if info is None:
        info = ipa_info(asset, cache)
    if info["bundleIdentifier"] != app["bundle"]:
        print(f"::warning::{app['name']}: the .ipa says {info['bundleIdentifier']}, expected {app['bundle']}.")
    version = info["version"] or release["tag_name"].lstrip("v")
    details = json.loads(file_from_repo(app["repo"], app["details"]))
    details.pop("appPermissions", None)  # always the ones read from the .ipa

    entry = {
        "version": version,
        "buildVersion": info["buildVersion"],
        "date": release["published_at"],
        "localizedDescription": release_notes(app["repo"], release, version),
        "downloadURL": asset["browser_download_url"],
        "size": asset["size"],
        "minOSVersion": info["minOSVersion"],
    }
    older = [v for v in old.get("versions", []) if isinstance(v, dict) and v.get("version") != version]

    result = {
        "name": app["name"],
        "bundleIdentifier": info["bundleIdentifier"],
        "developerName": OWNER,
        "category": app["category"],
    }
    result.update(details)
    result["versions"] = [entry] + older[:KEEP_VERSIONS - 1]
    result["appPermissions"] = info["appPermissions"]
    ordered = {key: result[key] for key in APP_ORDER if key in result}
    ordered.update({key: value for key, value in result.items() if key not in ordered})
    # The older single-version fields, for installers that don't read `versions`.
    ordered.update({
        "version": entry["version"],
        "versionDate": entry["date"],
        "versionDescription": entry["localizedDescription"],
        "downloadURL": entry["downloadURL"],
        "size": entry["size"],
    })
    return ordered


def main():
    gist_id = os.environ.get("GIST_ID", "").strip().rstrip("/").split("/")[-1]
    gist_token = os.environ.get("GIST_TOKEN", "")
    file_name = os.environ.get("SOURCE_FILE", "evropiani.json")
    cache_file = os.environ.get("CACHE_FILE", "")

    old_text, old = "", {}
    if gist_id:
        gist = json.loads(request(f"https://api.github.com/gists/{gist_id}", gist_token))
        file = gist.get("files", {}).get(file_name)
        if file:
            old_text = file.get("content") or ""
            if file.get("truncated"):
                old_text = request(file["raw_url"]).decode("utf-8")
            old = json.loads(old_text)
    old_apps = {a.get("bundleIdentifier"): a for a in old.get("apps", []) if isinstance(a, dict)}

    cache = {}
    if cache_file and os.path.exists(cache_file):
        with open(cache_file, encoding="utf-8") as f:
            cache = json.load(f)

    source = dict(SOURCE)
    apps = [a for a in (build_app(app, old_apps, cache) for app in APPS) if a]
    listed = {a["bundleIdentifier"] for a in apps}
    featured = [bundle for bundle in FEATURED if bundle in listed]
    if featured:
        source["featuredApps"] = featured
    source["apps"] = apps
    source["news"] = old.get("news", [])
    source["expanded"] = EXPANDED
    text =json.dumps(source, indent=2, ensure_ascii=False) + "\n"

    if cache_file:
        os.makedirs(os.path.dirname(cache_file) or ".", exist_ok=True)
        with open(cache_file, "w", encoding="utf-8") as f:
            json.dump(cache, f, indent=1)
    if os.environ.get("OUTPUT"):
        with open(os.environ["OUTPUT"], "w", encoding="utf-8") as f:
            f.write(text)

    for app in source["apps"]:
        older = ", ".join(v["version"] for v in app["versions"][1:]) or "none"
        print(f"{app['name']} {app['version']} ({app['bundleIdentifier']}); older versions: {older}")
    print(f"Featured: {', '.join(featured) or 'the first five (none listed)'}")
    print(f"News items kept: {len(source['news'])}")
    theme = EXPANDED["theme"]
    print(f"FlareStore: {theme['appearance']} on {theme['background']}, accent {theme['accent']}, "
          f"buttons: {', '.join(b['title'] for b in EXPANDED['buttons'])}")
    if text == old_text:
        print("The source is already up to date.")
        if os.environ.get("WEBSITE_ALWAYS"):
            update_website(wait=False)
        return 0
    if not (gist_id and gist_token):
        print("No GIST_TOKEN or gist id; the gist is not written.")
        return 0
    request(f"https://api.github.com/gists/{gist_id}", gist_token, method="PATCH",
            body={"files": {file_name: {"content": text}}})
    print(f"Updated {file_name} in gist {gist_id}.")
    update_website()
    return 0


def update_website(wait=True):
    """Starts the website's deploy, which copies the gist to its apps.json."""
    token = os.environ.get("WEBSITE_TOKEN", "")
    if not token:
        print("No WEBSITE_TOKEN; the website's copy follows on its own timer.")
        return
    if wait:
        time.sleep(20)  # let the gist's raw file catch up first
    try:
        request(f"https://api.github.com/repos/{OWNER}/Website/actions/workflows/pages.yml/dispatches",
                token, method="POST", body={"ref": "main"})
        print("Started the website's deploy, so its copy of the source follows.")
    except urllib.error.HTTPError as error:
        print(f"::warning::Could not start the website's deploy (HTTP {error.code}); its timer will catch up.")


if __name__ == "__main__":
    sys.exit(main())
