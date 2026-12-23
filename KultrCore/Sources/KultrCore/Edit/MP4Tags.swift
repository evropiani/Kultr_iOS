import Foundation

/**
 * The iTunes-style item list of an MP4/M4A file (moov/udta/meta/ilst),
 * rewritten in place. When the movie box grows or shrinks and sits before
 * the audio, every chunk offset is moved by the same amount.
 */
enum MP4Tags {
    struct Atom {
        var type: String
        /** Where the atom (its header) starts, and its whole size. */
        var start: Int
        var size: Int
        var headerSize: Int

        var contentStart: Int { start + headerSize }
        var end: Int { start + size }
    }

    static func atoms(_ b: [UInt8], from start: Int, to end: Int) -> [Atom] {
        var result: [Atom] = []
        var offset = start
        while offset + 8 <= end {
            var size = Bytes.be(b, offset, 4)
            var header = 8
            if size == 1 {
                guard offset + 16 <= end else { break }
                size = Bytes.be(b, offset + 8, 8)
                header = 16
            } else if size == 0 {
                size = end - offset
            }
            // Compared without adding: a damaged file can claim a size that no number holds.
            guard size >= header, size <= end - offset else { break }
            result.append(Atom(type: Bytes.fourCC(b, offset + 4), start: offset, size: size, headerSize: header))
            offset += size
        }
        return result
    }

    static func atom(_ type: String, _ content: [UInt8]) -> [UInt8] {
        Bytes.be(content.count + 8, 4) + Bytes.fourCC(type) + content
    }

    /** Where a "meta" atom's children start: it is a full atom in M4A files, a plain one in QuickTime files. */
    static func metaChildrenStart(_ b: [UInt8], _ meta: Atom) -> Int {
        Bytes.fourCC(b, meta.contentStart + 4) == "hdlr" ? meta.contentStart : meta.contentStart + 4
    }

    struct Located {
        var moov: Atom
        var udta: Atom?
        var meta: Atom?
        var ilst: Atom?
    }

    static func locate(_ b: [UInt8]) -> Located? {
        guard let moov = atoms(b, from: 0, to: b.count).first(where: { $0.type == "moov" }) else { return nil }
        var found = Located(moov: moov)
        found.udta = atoms(b, from: moov.contentStart, to: moov.end).first { $0.type == "udta" }
        if let udta = found.udta {
            found.meta = atoms(b, from: udta.contentStart, to: udta.end).first { $0.type == "meta" }
        }
        if let meta = found.meta {
            found.ilst = atoms(b, from: metaChildrenStart(b, meta), to: meta.end).first { $0.type == "ilst" }
        }
        return found
    }

    /** Whether the file is an MP4 at all ("ftyp" first). */
    static func isMP4(_ b: [UInt8]) -> Bool { Bytes.fourCC(b, 4) == "ftyp" }

    /** The sample entry of the first audio track: "mp4a" (AAC) or "alac". */
    static func codec(_ b: [UInt8]) -> String? {
        guard let moov = atoms(b, from: 0, to: b.count).first(where: { $0.type == "moov" }) else { return nil }
        for trak in atoms(b, from: moov.contentStart, to: moov.end) where trak.type == "trak" {
            let path = ["mdia", "minf", "stbl", "stsd"]
            var current = trak
            var ok = true
            for name in path {
                guard let next = atoms(b, from: current.contentStart, to: current.end).first(where: { $0.type == name }) else { ok = false; break }
                current = next
            }
            // stsd: version and flags, entry count, then the first entry's size and type.
            if ok, current.size >= 24 { return Bytes.fourCC(b, current.contentStart + 12) }
        }
        return nil
    }

    // ----------------------------------------------------------- reading --

    struct Item {
        var type: String
        var bytes: [UInt8]
    }

    static func items(_ b: [UInt8]) -> [Item] {
        guard let ilst = locate(b)?.ilst else { return [] }
        return atoms(b, from: ilst.contentStart, to: ilst.end).map { Item(type: $0.type, bytes: Array(b[$0.start..<$0.end])) }
    }

    /** A "----:com.apple.iTunes:iTunSMPB" item: the encoder's delay, padding and length. */
    static func isGaplessNote(_ item: Item) -> Bool {
        guard item.type == "----" else { return false }
        let b = item.bytes
        return atoms(b, from: 8, to: b.count).contains { child in
            child.type == "name" && child.size >= 12 && String(decoding: b[(child.contentStart + 4)..<child.end], as: UTF8.self) == "iTunSMPB"
        }
    }

    /** The first "data" atom of an item: its type code and value. */
    static func data(_ item: Item) -> (type: Int, value: [UInt8])? {
        let b = item.bytes
        for child in atoms(b, from: 8, to: b.count) where child.type == "data" && child.size >= 16 {
            return (Bytes.be(b, child.contentStart, 4) & 0xFFFFFF, Array(b[(child.contentStart + 8)..<child.end]))
        }
        return nil
    }

    static let names: [TagField: String] = [
        .title: "\u{A9}nam", .artist: "\u{A9}ART", .album: "\u{A9}alb", .albumArtist: "aART",
        .year: "\u{A9}day", .genre: "\u{A9}gen", .lyrics: "\u{A9}lyr", .track: "trkn", .disc: "disk",
    ]

    static func values(_ b: [UInt8]) -> TagValues {
        var values = TagValues()
        for item in items(b) {
            guard let (_, value) = data(item) else { continue }
            let text = String(decoding: value, as: UTF8.self)
            switch item.type {
            case "\u{A9}nam": values.offer(.title, text)
            case "\u{A9}ART": values.offer(.artist, text)
            case "\u{A9}alb": values.offer(.album, text)
            case "aART": values.offer(.albumArtist, text)
            case "\u{A9}day": values.offer(.year, text)
            case "\u{A9}gen": values.offer(.genre, text)
            case "\u{A9}lyr": values.offer(.lyrics, text)
            case "gnre" where value.count >= 2:
                let index = Bytes.be(value, 0, 2) - 1
                if index >= 0, index < AudioTagReader.genres.count { values.offer(.genre, AudioTagReader.genres[index]) }
            case "trkn" where value.count >= 4:
                let number = Bytes.be(value, 2, 2)
                if number > 0 { values.offer(.track, String(number)) }
            case "disk" where value.count >= 4:
                let number = Bytes.be(value, 2, 2)
                if number > 0 { values.offer(.disc, String(number)) }
            case "covr":
                if values.cover == nil, !value.isEmpty { values.cover = CoverArt(data: Data(value)) }
            default: break
            }
        }
        return values
    }

    // ----------------------------------------------------------- writing --

    static func textItem(_ type: String, _ text: String) -> [UInt8] {
        atom(type, atom("data", Bytes.be(1, 4) + Bytes.be(0, 4) + Array(text.utf8)))
    }

    static func numberItem(_ type: String, number: Int, total: Int) -> [UInt8] {
        var value = [0, 0] + Bytes.be(number, 2) + Bytes.be(total, 2)
        if type == "trkn" { value += [0, 0] }
        return atom(type, atom("data", Bytes.be(0, 4) + Bytes.be(0, 4) + value))
    }

    static func coverItem(_ art: CoverArt) -> [UInt8] {
        atom("covr", atom("data", Bytes.be(art.isPNG ? 14 : 13, 4) + Bytes.be(0, 4) + Array(art.data)))
    }

    static func applied(_ changes: TagChanges, to original: [Item]) -> [Item] {
        var items = original
        for (field, value) in changes.fields {
            guard let name = names[field] else { continue }
            let old = items.first { $0.type == name }
            let position = items.firstIndex { $0.type == name }
            items.removeAll { $0.type == name || (field == .genre && $0.type == "gnre") }
            guard !value.isEmpty else { continue }
            var newItem: Item
            if field == .track || field == .disc {
                let oldValue = old.flatMap { data($0)?.value } ?? []
                let oldTotal = oldValue.count >= 6 ? Bytes.be(oldValue, 4, 2) : 0
                let (number, total) = TagChanges.numberAndTotal(value)
                guard let number else { continue }
                newItem = Item(type: name, bytes: numberItem(name, number: number, total: total ?? oldTotal))
            } else {
                newItem = Item(type: name, bytes: textItem(name, value))
            }
            if let position, position <= items.count {
                items.insert(newItem, at: position)
            } else {
                items.append(newItem)
            }
        }
        switch changes.cover {
        case .keep: break
        case .remove: items.removeAll { $0.type == "covr" }
        case .set(let art):
            items.removeAll { $0.type == "covr" }
            items.append(Item(type: "covr", bytes: coverItem(art)))
        }
        return items
    }

    /**
     * [b] with its item list changed. With [itemsFrom], the list starts as
     * that file's (to carry the tags over to a re-encoded copy).
     */
    /**
     * [b] with [changes] in its item list. [other], when given, is where the
     * items come from (the original of a cut file). After a cut, the old
     * gapless note (iTunSMPB) would give the old length, so it is dropped;
     * [b]'s own, written for the new sound, stays.
     */
    static func apply(_ changes: TagChanges, to b: [UInt8], itemsFrom other: [UInt8]? = nil, afterCut: Bool = false) throws -> [UInt8] {
        guard isMP4(b), let found = locate(b) else { throw EditError.damaged }
        let top = atoms(b, from: 0, to: b.count)
        if top.contains(where: { $0.type == "moof" }) { throw EditError("Kultr can't change the tags of a fragmented MP4 file.") }
        var startItems = other.map { items($0) } ?? items(b)
        if afterCut {
            startItems.removeAll(where: isGaplessNote)
            if other != nil { startItems += items(b).filter(isGaplessNote) }
        }
        let newItems = applied(changes, to: startItems)
        let ilst = atom("ilst", newItems.flatMap { $0.bytes })

        // meta: keep its other children (the handler), with the new list.
        var metaChildren: [UInt8] = []
        var metaIsFull = true
        if let meta = found.meta {
            let childrenStart = metaChildrenStart(b, meta)
            metaIsFull = childrenStart != meta.contentStart
            for child in atoms(b, from: childrenStart, to: meta.end) where child.type != "ilst" && child.type != "free" {
                metaChildren += b[child.start..<child.end]
            }
        }
        if !atoms(metaChildren, from: 0, to: metaChildren.count).contains(where: { $0.type == "hdlr" }) {
            metaChildren = atom("hdlr", Bytes.be(0, 4) + Bytes.be(0, 4) + Bytes.fourCC("mdir") + Bytes.fourCC("appl") + [UInt8](repeating: 0, count: 9)) + metaChildren
        }
        let meta = atom("meta", (metaIsFull ? Bytes.be(0, 4) : []) + metaChildren + ilst)

        var udtaChildren: [UInt8] = []
        var metaPlaced = false
        if let udta = found.udta {
            for child in atoms(b, from: udta.contentStart, to: udta.end) {
                if child.type == "meta" {
                    if !metaPlaced { udtaChildren += meta; metaPlaced = true }
                } else {
                    udtaChildren += b[child.start..<child.end]
                }
            }
        }
        if !metaPlaced { udtaChildren += meta }
        let udta = atom("udta", udtaChildren)

        var moovChildren: [UInt8] = []
        var udtaPlaced = false
        for child in atoms(b, from: found.moov.contentStart, to: found.moov.end) {
            if child.type == "udta" {
                if !udtaPlaced { moovChildren += udta; udtaPlaced = true }
            } else {
                moovChildren += b[child.start..<child.end]
            }
        }
        if !udtaPlaced { moovChildren += udta }
        var moov = atom("moov", moovChildren)

        let delta = moov.count - found.moov.size
        let mediaAfter = top.contains { $0.type == "mdat" && $0.start > found.moov.start }
        if delta != 0 && mediaAfter {
            shiftChunkOffsets(&moov, by: delta)
        }
        return Array(b[0..<found.moov.start]) + moov + Array(b[found.moov.end...])
    }

    /** Adds [delta] to every chunk offset (stco, co64) in a moov atom. */
    static func shiftChunkOffsets(_ moov: inout [UInt8], by delta: Int) {
        let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]
        func walk(_ start: Int, _ end: Int, depth: Int = 0) {
            for child in atoms(moov, from: start, to: end) {
                if containers.contains(child.type) {
                    if depth < 8 { walk(child.contentStart, child.end, depth: depth + 1) }
                } else if child.type == "stco" || child.type == "co64" {
                    let wide = child.type == "co64"
                    let count = Bytes.be(moov, child.contentStart + 4, 4)
                    var i = child.contentStart + 8
                    for _ in 0..<count {
                        let width = wide ? 8 : 4
                        guard i + width <= child.end else { break }
                        let value = Bytes.be(moov, i, width) &+ delta
                        let bytes = Bytes.be(value, width)
                        for k in 0..<width { moov[i + k] = bytes[k] }
                        i += width
                    }
                }
            }
        }
        walk(8, moov.count)
    }
}
