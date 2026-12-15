import Foundation

/// Contenido privado por formulario que viaja cifrado por Sync LAN (TLS con pinning + Bearer token)
/// para garantizar paridad 100% entre Mac e iPad (enlaces, claves del buzón/llavero y seguimiento).
struct WebSubmissionFormAsset: Codable, Equatable {
    var enlacesText: String?
    var tracking: WebTaskTrackingState?
    var privateKeyBase64: String?
    var readToken: String?
    var peerJSON: String?
    var peerSplitJSON: String?
    var passportJSON: String?
}

struct WebSubmissionAssetsBundle: Codable, Equatable {
    var version: Int = 1
    var updatedAtEpochMs: Int64 = 0
    var accountKey: String?
    var forms: [String: WebSubmissionFormAsset] = [:]
}

enum WebSubmissionLanSync {
    struct MergeOutcome: Equatable {
        let merged: WebSubmissionAssetsBundle
        let changedLocal: Bool
        let changedRemote: Bool
    }

    static func merge(local: WebSubmissionAssetsBundle, remote: WebSubmissionAssetsBundle) -> MergeOutcome {
        var merged = WebSubmissionAssetsBundle(
            version: 1,
            updatedAtEpochMs: max(local.updatedAtEpochMs, remote.updatedAtEpochMs),
            accountKey: local.accountKey ?? remote.accountKey,
            forms: [:]
        )
        var changedLocal = local.accountKey == nil && remote.accountKey != nil
        var changedRemote = remote.accountKey == nil && local.accountKey != nil

        let allFormIds = Set(local.forms.keys).union(remote.forms.keys)
        for formId in allFormIds {
            let l = local.forms[formId]
            let r = remote.forms[formId]
            switch (l, r) {
            case let (l?, nil):
                merged.forms[formId] = l
                changedRemote = true
            case let (nil, r?):
                merged.forms[formId] = r
                changedLocal = true
            case let (l?, r?):
                let mergedTracking = mergeTracking(local: l.tracking, remote: r.tracking)
                let combined = WebSubmissionFormAsset(
                    enlacesText: nonEmpty(l.enlacesText) ?? nonEmpty(r.enlacesText),
                    tracking: mergedTracking.merged,
                    privateKeyBase64: nonEmpty(l.privateKeyBase64) ?? nonEmpty(r.privateKeyBase64),
                    readToken: nonEmpty(l.readToken) ?? nonEmpty(r.readToken),
                    peerJSON: mergePeerJSON(local: l.peerJSON, remote: r.peerJSON),
                    peerSplitJSON: nonEmpty(l.peerSplitJSON) ?? nonEmpty(r.peerSplitJSON),
                    passportJSON: nonEmpty(l.passportJSON) ?? nonEmpty(r.passportJSON)
                )
                if combined != l { changedLocal = true }
                if combined != r { changedRemote = true }
                merged.forms[formId] = combined
            case (nil, nil):
                break
            }
        }

        if changedLocal || changedRemote {
            merged.updatedAtEpochMs = max(
                max(local.updatedAtEpochMs, remote.updatedAtEpochMs),
                Int64(Date().timeIntervalSince1970 * 1000)
            )
        }
        return MergeOutcome(merged: merged, changedLocal: changedLocal, changedRemote: changedRemote)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    /// Fusiona dos `coevaluaciones.json` por clave `(evaluador|objetivo[|ronda])`,
    /// conservando todas las evaluaciones de ambos dispositivos y, si coinciden,
    /// la versión con `clientSubmittedAt` más reciente.
    static func mergePeerJSON(local: String?, remote: String?) -> String? {
        let localClean = nonEmpty(local)
        let remoteClean = nonEmpty(remote)
        guard let localClean else { return remoteClean }
        guard let remoteClean else { return localClean }
        if localClean == remoteClean { return localClean }

        let decoder = JSONDecoder()
        let localDict = try? decoder.decode([String: WebPeerEvaluationStore.Evaluation].self, from: Data(localClean.utf8))
        let remoteDict = try? decoder.decode([String: WebPeerEvaluationStore.Evaluation].self, from: Data(remoteClean.utf8))

        guard let localDict else { return remoteDict != nil ? remoteClean : localClean }
        guard let remoteDict else { return localClean }

        var merged = localDict
        for (key, remoteEval) in remoteDict {
            if let existing = merged[key] {
                if remoteEval.clientSubmittedAt > existing.clientSubmittedAt {
                    merged[key] = remoteEval
                }
            } else {
                merged[key] = remoteEval
            }
        }

        if merged == localDict { return localClean }
        if merged == remoteDict { return remoteClean }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(merged),
              let text = String(data: data, encoding: .utf8) else {
            return localClean
        }
        return text
    }

    private static func mergeTracking(
        local: WebTaskTrackingState?,
        remote: WebTaskTrackingState?
    ) -> (merged: WebTaskTrackingState?, changedLocal: Bool, changedRemote: Bool) {
        switch (local, remote) {
        case (nil, nil):
            return (nil, false, false)
        case let (l?, nil):
            return (l, false, true)
        case let (nil, r?):
            return (r, true, false)
        case let (l?, r?):
            var result = WebTaskTrackingState()
            let studentKeys = Set(l.students.keys).union(r.students.keys)
            for key in studentKeys {
                let lr = l.students[key]
                let rr = r.students[key]
                switch (lr, rr) {
                case let (a?, nil):
                    result.students[key] = a
                case let (nil, b?):
                    result.students[key] = b
                case let (a?, b?):
                    result.students[key] = WebStudentDeliveryRecord(
                        sentCount: max(a.sentCount, b.sentCount),
                        firstSentAtEpochMs: minOptional(a.firstSentAtEpochMs, b.firstSentAtEpochMs),
                        lastSentAtEpochMs: maxOptional(a.lastSentAtEpochMs, b.lastSentAtEpochMs),
                        firstOpenedAtEpochMs: minOptional(a.firstOpenedAtEpochMs, b.firstOpenedAtEpochMs),
                        lastOpenedAtEpochMs: maxOptional(a.lastOpenedAtEpochMs, b.lastOpenedAtEpochMs),
                        openCount: max(a.openCount, b.openCount)
                    )
                case (nil, nil):
                    break
                }
            }
            result.lastInboxCheckAtEpochMs = maxOptional(l.lastInboxCheckAtEpochMs, r.lastInboxCheckAtEpochMs)
            result.reminder = mergeReminder(local: l.reminder, remote: r.reminder)
            return (result, result != l, result != r)
        }
    }

    private static func mergeReminder(local: WebReminderSchedule?, remote: WebReminderSchedule?) -> WebReminderSchedule? {
        switch (local, remote) {
        case (nil, nil): return nil
        case let (l?, nil): return l
        case let (nil, r?): return r
        case let (l?, r?):
            if l.lastAutoReminderSentAtEpochMs != nil && r.lastAutoReminderSentAtEpochMs == nil { return l }
            if r.lastAutoReminderSentAtEpochMs != nil && l.lastAutoReminderSentAtEpochMs == nil { return r }
            if (l.lastAutoReminderSentAtEpochMs ?? 0) >= (r.lastAutoReminderSentAtEpochMs ?? 0) {
                return l
            }
            return r
        }
    }

    private static func minOptional(_ a: Int64?, _ b: Int64?) -> Int64? {
        switch (a, b) {
        case let (x?, y?): return min(x, y)
        case let (x?, nil): return x
        case let (nil, y?): return y
        case (nil, nil): return nil
        }
    }

    private static func maxOptional(_ a: Int64?, _ b: Int64?) -> Int64? {
        switch (a, b) {
        case let (x?, y?): return max(x, y)
        case let (x?, nil): return x
        case let (nil, y?): return y
        case (nil, nil): return nil
        }
    }

    // MARK: - Captura y aplicación local

    static func captureLocal(formInstanceIds: [String], baseFolder: URL? = nil) -> WebSubmissionAssetsBundle {
        var bundle = WebSubmissionAssetsBundle(
            version: 1,
            updatedAtEpochMs: 0,
            accountKey: WebSubmissionInbox.accountKey,
            forms: [:]
        )

        var allIds = Set(formInstanceIds)
        if let docs = baseFolder ?? defaultEntregasWebFolder(),
           let subdirs = try? FileManager.default.contentsOfDirectory(
               at: docs,
               includingPropertiesForKeys: [.isDirectoryKey],
               options: [.skipsHiddenFiles]
           ) {
            for url in subdirs where url.lastPathComponent != "portal" {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    allIds.insert(url.lastPathComponent)
                }
            }
        }

        for formId in allIds {
            let folder = folderURL(for: formId, baseFolder: baseFolder)
            let enlaces = folder.flatMap { try? String(contentsOf: $0.appendingPathComponent("enlaces-alumnado.txt"), encoding: .utf8) }
            let tracking = WebSubmissionTrackingStore.load(formInstanceId: formId, baseFolder: baseFolder)
            let hasTracking = !tracking.students.isEmpty || tracking.reminder != nil || tracking.lastInboxCheckAtEpochMs != nil
            let privateKey = WebSubmissionKeychain.load(reference: WebSubmissionKeychain.reference(for: formId))?.base64EncodedString()
            let readToken = WebSubmissionInbox.readToken(formInstanceId: formId)
            let peerJSON = folder.flatMap { try? String(contentsOf: $0.appendingPathComponent("coevaluaciones.json"), encoding: .utf8) }
            let peerSplitJSON = folder.flatMap { try? String(contentsOf: $0.appendingPathComponent(WebPeerColumnSplit.fileName), encoding: .utf8) }
            let passportJSON = folder.flatMap { try? String(contentsOf: $0.appendingPathComponent("pasaporte.json"), encoding: .utf8) }

            let asset = WebSubmissionFormAsset(
                enlacesText: nonEmpty(enlaces),
                tracking: hasTracking ? tracking : nil,
                privateKeyBase64: nonEmpty(privateKey),
                readToken: nonEmpty(readToken),
                peerJSON: nonEmpty(peerJSON),
                peerSplitJSON: nonEmpty(peerSplitJSON),
                passportJSON: nonEmpty(passportJSON)
            )
            if asset != WebSubmissionFormAsset() {
                bundle.forms[formId] = asset
            }
        }
        return bundle
    }

    static func applyToLocal(_ bundle: WebSubmissionAssetsBundle, baseFolder: URL? = nil) {
        if let accountKey = nonEmpty(bundle.accountKey), WebSubmissionInbox.accountKey == nil {
            WebSubmissionInbox.restoreAccountKey(accountKey)
        }

        for (formId, asset) in bundle.forms {
            if let folder = folderURL(for: formId, baseFolder: baseFolder) {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

                if let enlaces = nonEmpty(asset.enlacesText) {
                    let target = folder.appendingPathComponent("enlaces-alumnado.txt")
                    if !FileManager.default.fileExists(atPath: target.path) {
                        try? enlaces.write(to: target, atomically: true, encoding: .utf8)
                    }
                }
                if let peerJSON = nonEmpty(asset.peerJSON) {
                    let target = folder.appendingPathComponent("coevaluaciones.json")
                    let existing = try? String(contentsOf: target, encoding: .utf8)
                    if let merged = mergePeerJSON(local: existing, remote: peerJSON),
                       merged != existing {
                        try? merged.write(to: target, atomically: true, encoding: .utf8)
                    }
                }
                if let peerSplitJSON = nonEmpty(asset.peerSplitJSON) {
                    let target = folder.appendingPathComponent(WebPeerColumnSplit.fileName)
                    if !FileManager.default.fileExists(atPath: target.path) {
                        try? peerSplitJSON.write(to: target, atomically: true, encoding: .utf8)
                    }
                }
                if let passportJSON = nonEmpty(asset.passportJSON) {
                    let target = folder.appendingPathComponent("pasaporte.json")
                    if !FileManager.default.fileExists(atPath: target.path) {
                        try? passportJSON.write(to: target, atomically: true, encoding: .utf8)
                    }
                }
            }

            if let tracking = asset.tracking {
                let local = WebSubmissionTrackingStore.load(formInstanceId: formId, baseFolder: baseFolder)
                let merged = mergeTracking(local: local, remote: tracking)
                if merged.changedLocal, let finalTracking = merged.merged {
                    WebSubmissionTrackingStore.save(finalTracking, formInstanceId: formId, baseFolder: baseFolder)
                }
            }

            if let pkBase64 = nonEmpty(asset.privateKeyBase64),
               let pkData = Data(base64Encoded: pkBase64) {
                let ref = WebSubmissionKeychain.reference(for: formId)
                if WebSubmissionKeychain.load(reference: ref) == nil {
                    WebSubmissionKeychain.save(privateKey: pkData, reference: ref)
                }
            }

            if let readToken = nonEmpty(asset.readToken),
               WebSubmissionInbox.readToken(formInstanceId: formId) == nil {
                _ = WebSubmissionInbox.saveToken(readToken, name: WebSubmissionInbox.readTokenName(formInstanceId: formId))
            }
        }
    }

    private static func defaultEntregasWebFolder() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("EntregasWeb", isDirectory: true)
    }

    private static func folderURL(for formInstanceId: String, baseFolder: URL?) -> URL? {
        let root = baseFolder ?? defaultEntregasWebFolder()
        return root?.appendingPathComponent(formInstanceId, isDirectory: true)
    }
}
