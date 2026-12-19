import AppKit
import Foundation

extension Library {
    func smartFolderIDs(in group: SmartFolderGroup) -> [SmartFolderID] {
        allSmartFolderIDs.filter { $0.group == group }
    }

    func smartFolderTitle(_ id: SmartFolderID) -> String {
        if let customID = id.customID,
           let category = customSmartCategories.first(where: { $0.id == customID }) {
            return category.name
        }
        return id.title
    }

    func smartFolderIcon(_ id: SmartFolderID) -> String {
        if let customID = id.customID,
           let category = customSmartCategories.first(where: { $0.id == customID }) {
            return category.icon
        }
        return id.systemImage
    }

    func customSmartCategory(for id: SmartFolderID) -> CustomSmartCategory? {
        guard let customID = id.customID else { return nil }
        return customSmartCategories.first { $0.id == customID }
    }

    func smartFolderPreferencesChanged() {
        refreshDerivedSources()
    }

    /// Returns a user-facing error message, or nil when the category was saved.
    @discardableResult
    func saveCustomSmartCategory(id: UUID?, name: String, includes: [String],
                                 excludes: [String], icon: String? = nil) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "请输入类别名称。" }
        let cleanedIncludes = CustomSmartCategory.normalized(includes)
        let cleanedExcludes = CustomSmartCategory.normalized(excludes)
        guard !cleanedIncludes.isEmpty || !cleanedExcludes.isEmpty else {
            return "请至少添加一个包含词或排除词。"
        }
        let targetID = id ?? UUID()
        let targetSmartID = SmartFolderID.custom(targetID)
        let duplicate = allSmartFolderIDs.contains { other in
            other != targetSmartID
                && smartFolderTitle(other).localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !duplicate else { return "已有同名类别。" }
        let existing = customSmartCategories.first { $0.id == targetID }
        let requestedIcon = icon ?? existing?.icon ?? CustomSmartCategory.defaultIcon
        let resolvedIcon = CollectionIconCatalog.normalized(requestedIcon) ?? CustomSmartCategory.defaultIcon
        let createdAt = existing?.createdAt ?? Date()
        let category = CustomSmartCategory(id: targetID, name: trimmed,
                                           includes: cleanedIncludes, excludes: cleanedExcludes,
                                           icon: resolvedIcon, createdAt: createdAt)
        do {
            try customSmartCategoryDatabase.upsert(category)
        } catch {
            let message = "无法保存自定义类别。\n\(error.localizedDescription)"
            issue = message
            return message
        }
        if let index = customSmartCategories.firstIndex(where: { $0.id == targetID }) {
            customSmartCategories[index] = category
        } else {
            customSmartCategories.append(category)
        }
        prepareSmartCategoryPrototypes()
        refreshDerivedSources()
        return nil
    }

    func deleteCustomSmartCategory(_ id: UUID) {
        do {
            try customSmartCategoryDatabase.delete(id)
        } catch {
            issue = "无法删除自定义类别。\n\(error.localizedDescription)"
            return
        }
        customSmartCategories.removeAll { $0.id == id }
        let smartID = SmartFolderID.custom(id)
        smartFolderSets.removeValue(forKey: smartID)
        smartFolderCounts.removeValue(forKey: smartID)
        prepareSmartCategoryPrototypes()
        if currentSource == .smartFolder(smartID) {
            selectSource(.allPhotos)
        } else {
            refreshDerivedSources()
        }
    }

    func makeSmartFolderContext() -> SmartFolderContext {
        var effectiveRatings = ratings
        for (id, value) in pending { effectiveRatings[id] = value }
        return SmartFolderContext(ratings: effectiveRatings, flags: flags, captures: captures,
                                  exportedPaths: exportedPaths,
                                  coordinates: workspace.coordinates ?? [:],
                                  addresses: workspace.addresses ?? [:],
                                  annotations: annotations, semanticVectors: semanticVectors,
                                  semanticPrototypes: smartCategoryPrototypes,
                                  thresholds: smartFolderThresholds,
                                  customCategories: customSmartCategories,
                                  qualityFindings: qualityFindings, qualityChecks: QualityCheck.selected(qualityMask))
    }

    // Folder results follow catalog order. A single rating affects only four rules,
    // so there's no need to scan the catalog or rerun the semantic classifiers.
    func refreshRatingFolders(for targets: [Photo]) {
        guard targets.count == 1, let photo = targets.first, smartFolderTask == nil,
              smartFolderOrder[photo.id] != nil else {
            refreshSmartFolderSets()
            return
        }
        let rating = pending[photo.id] ?? ratings[photo.id] ?? 0
        let context = SmartFolderContext(ratings: [photo.id: rating], flags: flags)
        for id: SmartFolderID in [.fiveStar, .fourPlus, .unrated, .rawCleanup] {
            updateSmartFolder(id, photo: photo, included: SmartFolderEngine.matches(id, photo: photo, context: context))
        }
        syncDynamicScope()
    }

    func updateSmartFolder(_ id: SmartFolderID, photo: Photo, included: Bool) {
        guard let rank = smartFolderOrder[photo.id], let count = smartFolderSets[id]?.count else { return }
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            guard let item = smartFolderSets[id]?[mid], let order = smartFolderOrder[item.id] else { return }
            if order < rank { low = mid + 1 } else { high = mid }
        }
        let present = low < count && smartFolderSets[id]?[low].id == photo.id
        guard present != included else { return }
        if included { smartFolderSets[id]?.insert(photo, at: low) }
        else { smartFolderSets[id]?.remove(at: low) }
        smartFolderCounts[id] = smartFolderSets[id]?.count
    }

    func refreshSmartFolderSets() {
        smartFolderTask?.cancel()
        smartFolderGeneration &+= 1
        let generation = smartFolderGeneration
        smartFolderRefreshing = true
        let photos = allPhotos
        let context = makeSmartFolderContext()
        smartFolderTask = Task { [weak self] in
            let (sets, order) = await BackgroundTask.perform(priority: .utility) {
                let sets = SmartFolderEngine.evaluateAll(photos, context: context)
                var order: [URL: Int] = [:]
                order.reserveCapacity(photos.count)
                for (index, photo) in photos.enumerated() {
                    if index.isMultiple(of: 128), Task.isCancelled { break }
                    order[photo.id] = index
                }
                return (sets, order)
            }
            guard let self, !Task.isCancelled, generation == self.smartFolderGeneration else { return }
            self.smartFolderTask = nil
            self.smartFolderRefreshing = false
            self.smartFolderOrder = order
            self.smartFolderSets = sets
            self.smartFolderCounts = Dictionary(uniqueKeysWithValues: sets.map { ($0.key, $0.value.count) })
            self.syncDynamicScope()
        }
    }

    func prepareSmartCategoryPrototypes() {
        guard let embedder = semantic.activeEmbedder else {
            smartCategoryPrototypes = [:]
            smartPrototypesModel = nil
            smartPrototypesSignature = nil
            return
        }
        let model = semantic.manifest.identifier
        let builtInPrompts: [(SmartFolderID, String)] = SmartFolderID.allCases.compactMap { id in
            guard id.isCategory, let prompt = SmartFolderEngine.semanticPrompt(for: id) else { return nil }
            return (id, prompt)
        }
        let customPrompts: [(SmartFolderID, String)] = customSmartCategories.map { category in
            (.custom(category.id), SmartFolderEngine.semanticPrompt(for: category))
        }
        let prompts = builtInPrompts + customPrompts
        let signature = prompts.map { "\($0.0.rawValue)=\($0.1)" }.joined(separator: "\n")
        if smartPrototypesModel == model, smartPrototypesSignature == signature { return }
        smartPrototypeTask?.cancel()
        smartPrototypeTask = Task { [weak self] in
            let vectors = await BackgroundTask.perform(priority: .utility) { () -> [SmartFolderID: [Float]] in
                var result: [SmartFolderID: [Float]] = [:]
                for (id, prompt) in prompts {
                    if Task.isCancelled { break }
                    if let vector = try? embedder.encode(text: prompt),
                       vector.count == embedder.spec.embeddingDim {
                        result[id] = vector
                    }
                }
                return result
            }
            guard let self, !Task.isCancelled else { return }
            self.smartPrototypeTask = nil
            self.smartCategoryPrototypes = vectors
            self.smartPrototypesModel = model
            self.smartPrototypesSignature = signature
            self.refreshDerivedSources()
        }
    }

    func semanticAvailabilityChanged() {
        if semantic.isReady {
            prepareSmartCategoryPrototypes()
            scheduleSemanticQuery()
            startSearchIndex(cachedOnly: restoringSession)
        } else {
            semanticQueryTask?.cancel()
            semanticQueryTask = nil
            semanticQuery = nil
            semanticQueryEncoding = false
            clearVisualState()
            smartCategoryPrototypes = [:]
            smartPrototypesModel = nil
            smartPrototypesSignature = nil
            if !semanticVectors.isEmpty { semanticVectors = [:] }
            refreshDerivedSources()
            if searchActive { rebuild(keeping: selected?.id, fallback: index) }
            startSearchIndex(cachedOnly: true)
        }
    }
}
