import Foundation

/// AI 세션에 내주는 도구들. AI가 이 컴퓨터에서 할 수 있는 일은 여기 있는 것이 전부다:
/// 스캔 목록 읽기, 주의 없는 경로 체크하기, 앱 화면을 어떤 항목으로 옮기기, 지금 선택 보기.
/// 옮기거나 지우는 도구는 없고, 파일 내용은 보여주지 않는다.
@MainActor final class ChatTools {
    static let names = ["list_candidates", "select", "show", "get_selection"]
    static let lists: [Category] = [.apps, .folders, .files, .leftovers, .aiStorage]

    /// 아직 스캔이 안 끝난 목록을 AI가 물었다. 스캔이 끝나면 AI에게 알려 주도록 대화 쪽에서 받는다.
    var onScanNeeded: (Category) -> Void = { _ in }
    /// 대화가 끝났다. 그 뒤에 늦게 도착한 요청은 아무것도 바꾸지 못한다.
    var isClosed = false
    var hasUserRequest = true

    private let model: Model
    private let home: String
    // AI에게는 경로 대신 짧은 번호를 준다. 스캔에 없는 경로를 지어내 넘길 수 없게 하려는 것이다.
    private var pathIDs: [String: String] = [:]
    private var pathsByID: [String: String] = [:]
    private var itemIDs: [String: String] = [:]
    private var itemsByID: [String: String] = [:]

    init(model: Model, home: String = NSHomeDirectory()) {
        self.model = model
        self.home = home
    }

    var tools: [ChatTool] {
        [
            ChatTool(
                name: "list_candidates",
                description: """
                    Read one of the app's scan lists: what was found, how large it is, and when it was last used or changed. \
                    Categories: apps (apps with no recent use, with the files they left in Library), folders (folders whose \
                    contents have not changed for the threshold period), files (single files over the size floor, any age), \
                    leftovers (Library files for which no installed app was found; a command-line tool may still use them), \
                    aiStorage (disk space used by AI tools: items are app caches verified as safe to move, each with a caution, \
                    so only the person can tick them; view_only rows are sizes for information only, with the reason Dustoff \
                    never moves them, and they have no ids). \
                    Filter any category by name using query. For individual files use category files. Query can match part of the requested filename or relative path. Use folder_id \
                    to an item id from folders (or "selected" for the currently focused folder). When the user names a specific home \
                    directory, pass folder_path, e.g. "~/Downloads". For a topic or channel use query without guessing a directory. For videos use media_type "video"; return actual video files and exclude subtitles and JSON. Dustoff searches the local inventory built at launch and refreshed with 조사. These searches include small files and show matching rows on the left. \
                    Search results are loaded in batches of 200; use next_offset for the next page. Topic searches rank movies before other files and subtitle/metadata companions last, then sort by size; results come 25 at a time; pass offset for more. Each item has its size, last_used or \
                    last_changed (a date, or null when the app has no record) with days_ago, and its paths. Each path has its \
                    own size, a caution (null when there is none), whether it is ticked, and you_can_tick (with why_not when \
                    a path without a caution still has to be ticked by the person). If the list has not been scanned yet the \
                    result is "access_required" (first-time folder access setup), "scan_required" (ask them to press the named button in the named tab), or "scanning" (an investigation is in progress). The app will tell you when it is \
                    done.
                    """,
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "category": ["type": "string", "enum": Self.lists.map(\.rawValue)],
                        "query": ["type": "string", "minLength": 1],
                        "folder_id": ["type": "string"],
                        "folder_path": ["type": "string"],
                        "media_type": ["type": "string", "enum": ["video"]],
                        "offset": ["type": "integer", "minimum": 0],
                        "limit": ["type": "integer", "minimum": 1, "maximum": 50],
                    ],
                    "required": ["category"], "additionalProperties": false,
                ], run: guarded(list)),
            ChatTool(
                name: "select",
                description: """
                    Tick or untick paths in the app's lists, using the path ids from list_candidates. Ticking only marks a \
                    path for the person to review; nothing is moved until the person confirms in the app. You can tick only \
                    paths whose you_can_tick is true. Paths with a caution have to be ticked by the person. You can untick \
                    only what you ticked.
                    """,
                inputSchema: [
                    "type": "object",
                    "properties": ["path_ids": ["type": "array", "items": ["type": "string"]], "ticked": ["type": "boolean"]],
                    "required": ["path_ids", "ticked"], "additionalProperties": false,
                ], run: guarded(select)),
            ChatTool(
                name: "show",
                description: "Filter the left list to these exact items. Pass all matching item_ids together, including mixed categories. Use an empty array for no matches. Set for_review to true when the person wants to remove these files; this stages them for review.",
                inputSchema: [
                    "type": "object", "properties": [
                        "item_id": ["type": "string"],
                        "for_review": ["type": "boolean"],
                        "item_ids": ["type": "array", "items": ["type": "string"], "maxItems": 200],
                    ], "additionalProperties": false,
                ], run: guarded(show)),
            ChatTool(
                name: "get_selection",
                description: "List the paths that are ticked right now, who ticked each one (assistant or user), and their total size. pending_files are shown on the left but not ticked.",
                inputSchema: ["type": "object", "properties": [String: Any](), "additionalProperties": false],
                run: guarded { [self] _ in selection() }),
        ]
    }

    // MARK: 도구

    /// 도구는 이 객체를 붙들고 있다. 대화가 끝난 뒤 늦게 도착한 요청이 실행돼도 안전하게 거절하려는 것이다.
    private func guarded(_ run: @escaping @MainActor ([String: Any]) async -> ToolOutput) -> @MainActor ([String: Any]) async -> ToolOutput {
        { [self] arguments in isClosed ? failure("This conversation has ended.") : await run(arguments) }
    }

    private static let confirming = "The person is looking at the confirmation window, so the app cannot switch screens right now. Try again after they close it."

    private func list(_ arguments: [String: Any]) async -> ToolOutput {
        guard let name = arguments["category"] as? String, let category = Category(rawValue: name), Self.lists.contains(category)
        else { return failure("category must be one of: apps, folders, files, leftovers, aiStorage") }
        guard hasUserRequest else { return failure("Wait for the person to say what they want investigated before reading a list.") }
        var query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if query.hasPrefix(home + "/") { query = "~" + query.dropFirst(home.count) }
        let folderID = arguments["folder_id"] as? String
        let folderPath = arguments["folder_path"] as? String
        let mediaType = arguments["media_type"] as? String
        guard mediaType == nil || mediaType == "video" else { return failure("media_type must be video when provided.") }
        let scoped = folderID != nil || folderPath != nil || mediaType != nil
        guard !scoped || category == .files else { return failure("Use category files with a folder or media filter.") }
        let targeted = category == .files && (!query.isEmpty || scoped)
        if !model.isScanned(category) {
            guard !model.isConfirming else { return failure(Self.confirming) }
            onScanNeeded(category)
            if model.awaitsAccess(category) {
                return json(["status": "access_required", "category": name, "button": L("폴더 함께 허용…", "Allow Folders Together…"), "alternative": L("기존 권한 사용", "Use Current Permissions")])
            }
            if model.isInvestigating(category) {
                return json(["status": "scanning", "category": name, "tab": category.title])
            }
            return json(["status": "scan_required", "category": name, "tab": category.title, "button": L("조사", "Scan")])
        }
        if category == .leftovers && model.leftoversUnavailable {
            return json(["status": "unavailable", "reason": "The app could not get the list of installed apps, so it did not judge leftovers."])
        }
        let rows: [Item]
        let offset = max(0, arguments["offset"] as? Int ?? 0)
        let batchStart = targeted ? offset - offset % FolderScan.FileQuery.limit : 0
        if targeted {
            let folder: String?
            if let folderID {
                guard folderPath == nil else { return failure("Pass one folder scope.") }
                if folderID == "selected" {
                    if let item = model.focused, item.category == .folders { folder = item.id }
                    else if model.category == .files, let active = model.fileQuery?.folder { folder = active }
                    else {
                        return failure("No folder is currently selected. Ask which folder to investigate.")
                    }
                } else {
                    guard let id = itemsByID[folderID], model.listed(.folders).contains(where: { $0.id == id }) else {
                        return failure("Unknown folder. Use the folder path supplied by the person.")
                    }
                    folder = id
                }
            } else if let folderPath {
                let path = folderPath.hasPrefix("~/") ? home + "/" + folderPath.dropFirst(2) : folderPath
                folder = String(path.reversed().drop(while: { $0 == "/" }).reversed())
            } else { folder = nil }
            let found = await model.findFiles(.init(name: query, folder: folder, offset: batchStart, videosOnly: mediaType == "video"), home: URL(fileURLWithPath: home),
                                              isCurrent: { !self.isClosed })
            guard found else { return failure("The file list changed or is unavailable. Read the current list again.") }
            rows = model.visible
        } else {
            let candidates = model.inventoryRows(category)
            rows = query.isEmpty ? candidates : candidates.filter { $0.name.localizedCaseInsensitiveContains(query) }
        }
        let all = rows.sorted { lhs, rhs in
            if targeted {
                let a = FolderScan.FileKind(name: lhs.id), b = FolderScan.FileKind(name: rhs.id)
                if a != b { return a.rawValue < b.rawValue }
            }
            return lhs.total == rhs.total ? lhs.id < rhs.id : lhs.total > rhs.total
        }
        let withinBatch = offset - batchStart
        let page = all.dropFirst(withinBatch).prefix(min(max(1, arguments["limit"] as? Int ?? 25), 50))
        let hasMoreBatches = targeted && model.moreFileMatches
        let remaining = max(0, all.count - withinBatch - page.count)
        var result: [String: Any] = [
            "status": "ready", "category": name, "threshold_days": model.thresholdDays,
            "size_floor": sizeText(targeted || category == .aiStorage ? 0 : model.minimumBytes),
            "total": batchStart + all.count, "total_is_exact": !hasMoreBatches && batchStart == 0,
            "offset": offset, "remaining": remaining + (hasMoreBatches ? 1 : 0), "items": page.map(describe),
        ]
        if !model.volumes.isEmpty, category == .folders || category == .files {
            result["external_drives"] = model.volumes.map { shown($0.url.path) }
        }
        if targeted, let folder = model.fileQuery?.folder { result["folder_path"] = shown(folder) }
        if category == .aiStorage {
            // 용량만 보여주는 행에는 번호를 주지 않는다. 체크하거나 화면에 띄울 수 없다.
            let rows = query.isEmpty ? model.aiRows : model.aiRows.filter { $0.name.localizedCaseInsensitiveContains(query) }
            result["view_only"] = rows.map { row in
                let size = switch row.measure {
                case .bytes(let bytes): sizeText(bytes)
                case .unreadable: "unreadable"
                case .notFollowed: "not measured (a link or another volume)"
                }
                let reason = [row.reason, row.caution].compactMap { $0 }.joined(separator: " ")
                return ["name": row.name, "size": size, "reason": reason]
            }
            result["total_ai_storage"] = sizeText(model.aiTotalBytes)
        }
        if remaining > 0 { result["next_offset"] = offset + page.count }
        else if hasMoreBatches { result["next_offset"] = batchStart + FolderScan.FileQuery.limit }
        return json(result)
    }

    private func select(_ arguments: [String: Any]) -> ToolOutput {
        guard let ids = arguments["path_ids"] as? [String], let ticked = arguments["ticked"] as? Bool else {
            return failure("path_ids (an array of path ids) and ticked (true or false) are both required")
        }
        let requestedPaths = Set(ids.compactMap { pathsByID[$0] })
        let results: [[String: Any]] = ids.map { id in
            guard let path = pathsByID[id] else { return ["id": id, "refused": Self.explain(.unknown)] }
            let refusal = model.assistantSelect(path, ticked)
            return refusal.map { ["id": id, "refused": Self.explain($0)] } ?? ["id": id, "ticked": ticked]
        }
        if ticked, !model.isConfirming {
            let matching = model.items.filter { item in
                model.canSelect(item) && item.paths.contains { requestedPaths.contains($0.path) }
            }
            if !matching.isEmpty { model.showMatches(matching, forReview: true) }
        }
        return json(["results": results, "selection": ["paths": model.selectedEntries.count, "size": sizeText(model.selectedBytes)]])
    }

    private func show(_ arguments: [String: Any]) -> ToolOutput {
        guard !model.isConfirming else { return failure(Self.confirming) }
        guard let ids = (arguments["item_ids"] as? [String]) ?? (arguments["item_id"] as? String).map({ [$0] }),
              ids.count <= 200 else { return failure("Pass an item_id or an array of up to 200 item_ids.") }
        let items = ids.compactMap { id in itemsByID[id].flatMap { model.index(of: $0) }.map { model.items[$0] } }
        guard items.count == ids.count, items.allSatisfy(model.canSelect) else {
            return failure("One or more items are no longer available. Read the current list again.")
        }
        model.showMatches(items, forReview: arguments["for_review"] as? Bool ?? false)
        return json(["shown": true, "count": items.count])
    }

    private func selection() -> ToolOutput {
        json([
            "paths": model.selectedEntries.map { entry in
                ["id": pathID(entry.path), "path": shown(entry.path), "size": sizeText(entry.bytes),
                 "ticked_by": model.assistantPicks.contains(entry.path) ? "assistant" : "user"]
            },
            "pending_files": model.pendingFiles.map { ["id": pathID($0.id), "path": shown($0.id)] },
            "size": sizeText(model.selectedBytes), "size_bytes": model.selectedBytes,
        ])
    }

    // MARK: 내보내는 모양

    private func describe(_ item: Item) -> [String: Any] {
        var object: [String: Any] = [
            "id": itemID(item.id), "name": visible(item.name), "size": sizeText(item.total), "size_bytes": item.total,
            item.category == .apps ? "last_used" : "last_changed": item.lastDate.map(Self.day) ?? NSNull(),
            "paths": item.paths.map { entry in
                let refusal = model.assistantRefusal(for: entry.path)
                var path: [String: Any] = [
                    "id": pathID(entry.path), "path": shown(entry.path), "size": sizeText(entry.bytes),
                    "caution": entry.caution ?? NSNull(), "ticked": entry.included, "you_can_tick": refusal == nil,
                ]
                // 주의가 붙은 경로는 그 주의가 이유다. 주의가 없는데도 못 고르는 경우만 따로 알려 준다.
                if refusal == .carriesCaution {
                    path["why_not"] = "Something inside this folder has a caution, so only the person can tick it."
                }
                return path
            },
        ]
        if let date = item.lastDate {
            object["days_ago"] = Calendar.current.dateComponents([.day], from: date, to: .now).day ?? 0
        }
        if item.category == .files {
            let kind = FolderScan.FileKind(name: item.id)
            object["file_kind"] = kind == .video ? "video" : kind == .companion ? "subtitle_or_metadata" : "other"
        }
        if item.category == .apps {
            object["last_used_source"] = item.usageSource
            if let date = item.relatedActivity { object["related_file_changed"] = Self.day(date) }
        }
        if item.category == .folders || item.category == .files { object["can_be_recreated"] = item.regenerable }
        if let change = item.change { object["change_since_last_scan"] = changeText(change) }
        return object
    }

    /// 홈 폴더의 절대 경로(사용자 이름이 들어 있다)는 내보내지 않는다.
    private func shown(_ path: String) -> String {
        visible(path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
    }

    private func pathID(_ path: String) -> String {
        if let id = pathIDs[path] { return id }
        let id = "p\(pathIDs.count + 1)"
        pathIDs[path] = id
        pathsByID[id] = path
        return id
    }

    private func itemID(_ item: String) -> String {
        if let id = itemIDs[item] { return id }
        let id = "i\(itemIDs.count + 1)"
        itemIDs[item] = id
        itemsByID[id] = item
        return id
    }

    private static func day(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func explain(_ refusal: Model.AssistantRefusal) -> String {
        switch refusal {
        case .unknown: "No such path id. Call list_candidates again to get current ids."
        case .blocked: "This item cannot be selected right now: the person keeps it, it is in use, or it is no longer in the list."
        case .caution(let text):
            "This path has a caution (\(text)). Only the person can tick it, in the item's detail pane. Use show to bring the item up and tell them where to tick."
        case .carriesCaution: "Moving this folder would also move a path that has a caution. The person has to tick it themselves."
        case .notYours: "The person ticked this path. You can untick only what you ticked."
        case .confirming: "The person is looking at the confirmation window, so the selection cannot change right now."
        }
    }

    private func json(_ object: [String: Any]) -> ToolOutput {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return ToolOutput(text: data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
    }

    private func failure(_ message: String) -> ToolOutput {
        var output = json(["error": message])
        output.isError = true
        return output
    }
}
