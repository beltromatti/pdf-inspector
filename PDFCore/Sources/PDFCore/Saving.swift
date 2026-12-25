import Foundation

public enum SaveMode: String, Sendable, CaseIterable, Identifiable {
    case automatic, incremental, rewrite
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .automatic: L("Automatic")
        case .incremental: L("Append")
        case .rewrite: L("Rewrite")
        }
    }
}

public enum PDFSaver {
    public static func effectiveMode(_ mode: SaveMode, file: PDFFile, original: DocumentState, edited: DocumentState) -> SaveMode
    {
        if edited.requiresRewrite(from: original, file: file) { return .rewrite }
        switch mode {
        case .automatic: return file.hasSignatures ? .incremental : .rewrite
        default: return mode
        }
    }

    public static func save(file: PDFFile, original: DocumentState, edited: DocumentState, mode: SaveMode = .automatic) throws
        -> Data
    {
        let ed = PDFEditor(file)
        try apply(original: original, edited: edited, to: ed)
        if effectiveMode(mode, file: file, original: original, edited: edited) == .incremental {
            return ed.hasChanges ? ed.incremental().data : file.data
        }
        // A rewrite invalidates signatures anyway, so remove them rather than leave them broken
        if file.hasSignatures { Signatures.removeAll(from: ed) }
        Cleaner.apply(edited.cleanup, to: ed)
        let e = edited.encryption
        let enc: PDFEditor.Encryption =
            switch e.mode {
            case .keep: .keep
            case .none: .none
            case .set:
                .set(
                    e.algorithm, user: e.userPassword, owner: e.ownerPassword, permissions: e.permissions,
                    encryptMetadata: e.encryptMetadata)
            }
        return ed.rewrite(encryption: enc).data
    }

    static func apply(original o: DocumentState, edited e: DocumentState, to ed: PDFEditor) throws {
        for (n, obj) in e.objects where o.objects[n] != obj { ed.set(n, obj) }

        for (n, over) in e.pages where o.pages[n] != over {
            guard var d = ed.object(n)?.dictValue else { continue }
            for (k, v) in over.pairs { d[k] = v.isNull ? nil : v }
            ed.set(n, .dict(d))
        }

        if e.info != o.info {
            var d = PDFDict()
            let old = ed.resolve(ed.trailer["Info"])?.dictValue
            for x in e.info where !x.key.isEmpty {
                // Untouched fields keep their original encoding
                if let same = o.info.first(where: { $0.id == x.id }), same == x, let v = old?[x.key] {
                    d[x.key] = v
                } else if let v = x.object {
                    d[x.key] = v
                }
            }
            let ref = ed.trailer["Info"]?.refValue
            if d.isEmpty {
                ed.trailer["Info"] = nil
                if let ref { ed.free(ref.num) }
            } else if let ref {
                ed.set(ref.num, .dict(d))
            } else {
                ed.trailer["Info"] = .ref(ed.add(.dict(d)))
            }
        }

        var cat = ed.catalog
        if e.xmp != o.xmp || e.xmpBroken != o.xmpBroken {
            let ref = cat["Metadata"]?.refValue
            let body = e.xmp.map { Data($0.xml().utf8) } ?? e.xmpBroken.map { Data($0.utf8) }
            if let body {
                let s = PDFObject.stream(PDFStream(dict: ["Type": .name("Metadata"), "Subtype": .name("XML")], raw: body))
                if let ref { ed.set(ref.num, s) } else { cat["Metadata"] = .ref(ed.add(s)) }
            } else {
                cat["Metadata"] = nil
                if let ref { ed.free(ref.num) }
            }
        }
        for k in DocumentState.catalogKeys where e.catalog[k] != o.catalog[k] { cat[k] = e.catalog[k] }
        for (k, new, old) in [("ViewerPreferences", e.viewer, o.viewer), ("MarkInfo", e.markInfo, o.markInfo)] where new != old {
            if let r = cat[k]?.refValue, !new.isEmpty {
                ed.set(r.num, .dict(new))
            } else {
                cat[k] = new.isEmpty ? nil : .dict(new)
            }
        }
        if e.version != o.version {
            ed.headerVersion = e.version
            cat["Version"] =
                e.version.compare(ed.base.headerVersion, options: .numeric) == .orderedDescending ? .name(e.version) : nil
        }
        if e.documentID != o.documentID {
            ed.trailer["ID"] = e.documentID.count == 2 ? .array(e.documentID.map { .string($0, hex: true) }) : nil
        }
        if e.labels != o.labels {
            let nums = e.labels.sorted { $0.start < $1.start }.flatMap { r -> [PDFObject] in
                var d = PDFDict()
                if r.style != .none { d["S"] = .name(r.style.rawValue) }
                if !r.prefix.isEmpty { d["P"] = .text(r.prefix) }
                if r.first != 1 { d["St"] = .int(max(1, r.first)) }
                return [.int(r.start), .dict(d)]
            }
            cat["PageLabels"] = nums.isEmpty ? nil : .dict(["Nums": .array(nums)])
        }
        if e.attachments != o.attachments { applyAttachments(o.attachments, e.attachments, &cat, ed) }
        ed.catalog = cat
    }

    private static func applyAttachments(_ old: [Attachment], _ new: [Attachment], _ cat: inout PDFDict, _ ed: PDFEditor) {
        var removedSpecs = Set<Int>()
        var addedSpecs: [PDFObject] = []
        for a in old where !new.contains(where: { $0.id == a.id }) {
            if let r = a.spec?.refValue { removedSpecs.insert(r.num) }
            guard let page = a.page, let annot = a.annotation, ed.base.pages.indices.contains(page) else { continue }
            let pr = ed.base.pages[page].ref
            guard var pd = ed.object(pr.num)?.dictValue, let an = ed.resolve(pd["Annots"])?.arrayValue else { continue }
            let kept = PDFObject.array(an.filter { $0.refValue?.num != annot })
            if let r = pd["Annots"]?.refValue {
                ed.set(r.num, kept)
            } else {
                pd["Annots"] = kept
                ed.set(pr.num, .dict(pd))
            }
        }
        var names: [(Data, PDFObject)] = []
        for a in new {
            var spec = a.spec
            if old.first(where: { $0.id == a.id }) != a {
                var fs = ed.resolve(a.spec)?.dictValue ?? ["Type": .name("Filespec")]
                fs["F"] = .text(a.name)
                fs["UF"] = .text(a.name)
                fs["Desc"] = a.desc.isEmpty ? nil : .text(a.desc)
                fs["AFRelationship"] = a.relationship == "Unspecified" && a.newData == nil ? nil : .name(a.relationship)
                var ef = ed.resolve(fs["EF"])?.dictValue ?? PDFDict()
                let sref = (ef["UF"] ?? ef["F"])?.refValue
                var s =
                    sref.flatMap { ed.object($0.num)?.streamValue }
                    ?? PDFStream(dict: ["Type": .name("EmbeddedFile")], raw: Data())
                var p = ed.resolve(s.dict["Params"])?.dictValue ?? PDFDict()
                if let d = a.newData {
                    s.raw = Zlib.deflate(d)
                    s.dict["Filter"] = .name("FlateDecode")
                    p["Size"] = .int(d.count)
                    p["CheckSum"] = .string(Hash.md5(d), hex: true)
                }
                p["CreationDate"] = a.creation.map { .string(Data($0.pdfString.utf8), hex: false) }
                p["ModDate"] = a.modified.map { .string(Data($0.pdfString.utf8), hex: false) }
                s.dict["Params"] = p.isEmpty ? nil : .dict(p)
                s.dict["Subtype"] = a.mime.isEmpty ? nil : .name(a.mime)
                if let sref {
                    ed.set(sref.num, .stream(s))
                } else {
                    let r = PDFObject.ref(ed.add(.stream(s)))
                    ef["F"] = r
                    ef["UF"] = r
                }
                fs["EF"] = .dict(ef)
                if let r = a.spec?.refValue {
                    ed.set(r.num, .dict(fs))
                } else {
                    spec = .ref(ed.add(.dict(fs)))
                    if a.newData != nil { addedSpecs.append(spec!) }
                }
            }
            if a.page == nil, let spec {
                var key = a.newData == nil ? a.key ?? PDFText.encode(a.name) : PDFText.encode(a.name)
                while names.contains(where: { $0.0 == key }) { key.append(0x5F) }
                names.append((key, spec))
            }
        }
        names.sort { $0.0.lexicographicallyPrecedes($1.0) }
        ed.updateDict(in: &cat, key: "Names") {
            $0["EmbeddedFiles"] =
                names.isEmpty ? nil : .dict(["Names": .array(names.flatMap { [.string($0.0, hex: false), $0.1] })])
        }
        var af = (ed.resolve(cat["AF"])?.arrayValue ?? []).filter { !removedSpecs.contains($0.refValue?.num ?? -1) }
        af += addedSpecs
        cat["AF"] = af.isEmpty ? nil : .array(af)
        removedSpecs.forEach(ed.free)
    }
}
