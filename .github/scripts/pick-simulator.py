"""Prints the id of an iPhone Pro on the newest runtime whose name contains the argument: pick-simulator.py 26"""
import json
import subprocess
import sys

listed = subprocess.run(["xcrun", "simctl", "list", "devices", "available", "-j"], check=True, capture_output=True).stdout
devices = json.loads(listed)["devices"]
for runtime in sorted((name for name in devices if "iOS-" + sys.argv[1] in name), reverse=True):
    phones = [phone for phone in devices[runtime] if phone["name"].startswith("iPhone") and "Pro" in phone["name"] and "Max" not in phone["name"]]
    if phones:
        print(phones[0]["udid"])
        break
