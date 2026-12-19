import AppKit
import Foundation

extension Library {
    // MARK: - Search index
    func clearSearch() {
        let hadVisual = visualSearchActive || visualSearching
        clearVisualState()
        if !searchQuery.isEmpty {
            searchQuery = ""
        } else if hadVisual {
            rebuild(keeping: selected?.id, fallback: index)
        }
    }

    func mergeAnnotations(_ batch: [URL: SearchAnnotation]) {
        guard !batch.isEmpty else { return }
        annotations.merge(batch) { _, new in new }
        analyticsDirty = true
        refreshDerivedSources()
        if searchActive { rebuild(keeping: selected?.id, fallback: index) }
    }

    /// Injects cached SigLIP 2 vectors, matching the search index build path.
    func mergeSemanticVectors(_ batch: [URL: [Float]]) {
        guard !batch.isEmpty else { return }
        semanticVectors.merge(batch) { _, new in new }
        refreshDerivedSources()
        guard visualSearchActive else { return }
        if visualReferenceVector == nil, let reference = visualReference,
           let vector = semanticVectors[reference.id] {
            visualReferenceVector = vector
            visualSearching = false
        }
        refreshVisualMatches(keeping: selected?.id, fallback: index)
    }

    /// Finds photos similar to `photo` using its local SigLIP 2 image embedding.
    func findVisuallySimilar(to photo: Photo) {
        guard !inBin else { return }
        visualTask?.cancel()
        visualTask = nil
        clearVisualState()
        comparison = nil
        if !searchQuery.isEmpty { searchQuery = "" }
        if filter.active { filter = PhotoFilter() }

        var vector = semanticVectors[photo.id]
        if vector == nil {
            vector = storedSemanticVector(for: photo)
            if vector != nil { loadStoredSemanticVectors() }
        }
        if let vector, !vector.isEmpty {
            semanticVectors[photo.id] = vector
            visualReference = photo
            visualReferenceVector = vector
            visualAutoCompare = true
            if allPhotos.count >= 1_000 { rebuild(keeping: nil, fallback: 0) }
            refreshVisualMatches(keeping: nil, fallback: 0)
            return
        }

        guard semantic.isReady, let embedder = semantic.activeEmbedder else {
            issue = "查找视觉相似照片需要先在「设置 → AI」中开启 AI 语义搜索并下载 SigLIP 2 模型。"
            return
        }

        visualReference = photo
        visualAutoCompare = true
        visualSearching = true
        visualResults = []
        visualScores = [:]
        rebuild(keeping: nil, fallback: 0)

        let expected = photo.id
        let expectedDimension = embedder.spec.embeddingDim
        let cache = self.cache
        visualTask = Task { [weak self] in
            guard let image = await cache.thumbnail(expected) else {
                guard let self, !Task.isCancelled, self.visualReference?.id == expected else { return }
                self.visualTask = nil
                self.visualSearching = false
                self.visualReference = nil
                self.visualAutoCompare = false
                self.issue = "无法读取这张照片的缩略图来生成视觉特征。"
                self.rebuild(keeping: self.selected?.id, fallback: self.index)
                return
            }
            let embedded = await BackgroundTask.perform(priority: .userInitiated) {
                try? embedder.encode(image: image)
            }
            guard let self, !Task.isCancelled, self.visualReference?.id == expected else { return }
            self.visualTask = nil
            guard let embedded, embedded.count == expectedDimension else {
                self.visualSearching = false
                self.visualReference = nil
                self.visualAutoCompare = false
                self.issue = "这张照片的 SigLIP 2 视觉特征生成失败。"
                self.rebuild(keeping: self.selected?.id, fallback: self.index)
                return
            }
            self.semanticVectors[expected] = embedded
            self.visualReferenceVector = embedded
            self.visualSearching = false
            self.refreshVisualMatches(keeping: nil, fallback: 0)
        }
    }

    func setVisualThreshold(_ value: Float) {
        let clamped = min(VisualSimilarity.maximumThreshold,
                          max(VisualSimilarity.minimumThreshold, value))
        guard clamped != visualThreshold else { return }
        visualThreshold = clamped
        guard visualSearchActive else { return }
        refreshVisualMatches(keeping: selected?.id, fallback: index)
    }

    func storedSemanticVector(for photo: Photo) -> [Float]? {
        guard let key = SearchIndexStore.key(for: photo.id),
              let record = indexStore.load(key),
              record.semanticModel == semantic.manifest.identifier,
              let vector = record.semanticVector,
              vector.count == semantic.manifest.embeddingDim else { return nil }
        return vector
    }

    /// Falls back to the persisted local index when the in-memory build has not run.
    func loadStoredSemanticVectors() {
        let model = semantic.manifest.identifier
        let dimension = semantic.manifest.embeddingDim
        let store = indexStore
        let photos = allPhotos
        let known = semanticVectors
        visualSearching = true
        visualTask = Task { [weak self] in
            let batch = await store.storedVectors(for: photos, excluding: known, model: model, dimension: dimension)
            guard let self, !Task.isCancelled else { return }
            visualTask = nil
            visualSearching = rankingTask != nil
            let current = storage.kept
            let existing = semanticVectors
            mergeSemanticVectors(batch.filter { current[$0.key] != nil && existing[$0.key] == nil })
        }
    }

    func clearVisualState() {
        visualTask?.cancel()
        visualTask = nil
        rankingTask?.cancel()
        rankingTask = nil
        visualReference = nil
        visualReferenceVector = nil
        visualSearching = false
        visualAutoCompare = false
        visualResults = []
        visualScores = [:]
        if comparison?.source == .visualSimilarity { comparison = nil }
    }

    func refreshVisualMatches(keeping id: URL? = nil, fallback: Int = 0,
                                      rebuild shouldRebuild: Bool = true) {
        guard let reference = visualReference, let vector = visualReferenceVector else {
            visualResults = []
            visualScores = [:]
            if shouldRebuild { rebuild(keeping: id, fallback: fallback) }
            return
        }
        rankingTask?.cancel()
        let pool = allPhotos.isEmpty ? photos : allPhotos
        let vectors = semanticVectors
        let threshold = visualThreshold
        if pool.count >= 1_000 {
            visualSearching = true
            rankingTask = Task { [weak self] in
                let ranked = await VisualSimilarity.search(photos: pool, vectors: vectors, reference: reference.id,
                                                           vector: vector, threshold: threshold)
                guard let self, !Task.isCancelled else { return }
                rankingTask = nil
                visualSearching = visualTask != nil
                publishVisualMatches(ranked)
                rebuild(keeping: selected?.id ?? id, fallback: fallback)
            }
            return
        }
        rankingTask = nil
        visualSearching = visualTask != nil
        let ranked = VisualSimilarity.searchSync(photos: pool, vectors: vectors, reference: reference.id,
                                                 vector: vector, threshold: threshold)
        publishVisualMatches(ranked)
        if shouldRebuild { rebuild(keeping: id, fallback: fallback) }
    }

    func publishVisualMatches(_ ranked: [VisualSimilarityHit]) {
        let byID = storage.kept
        let removing = Set(removals.map { $0.photo.id })
        visualResults = ranked.compactMap { removing.contains($0.url) ? nil : byID[$0.url] }
        visualScores = Dictionary(uniqueKeysWithValues: ranked.compactMap { hit in
            guard byID[hit.url] != nil, !removing.contains(hit.url) else { return nil }
            return (hit.url, hit.score)
        })
        syncVisualComparison()
    }

    /// Keeps the temporary comparison in sync when the visual threshold changes,
    /// always pinning the original reference photo to the left pane.
    func syncVisualComparison() {
        guard visualSearchActive, let reference = visualReference else { return }
        let pool = Self.uniquePhotos([reference] + visualResults)
        let existing = comparison
        if var state = existing, state.source == .visualSimilarity {
            guard pool.count >= 2 else {
                comparison = nil
                return
            }
            let currentCandidate = state.photos.first(where: { $0.id != reference.id })?.id
            state.pool = pool
            state.pinned = reference.id
            let rest = pool.filter { $0.id != reference.id }
            if let currentCandidate,
               let position = rest.firstIndex(where: { $0.id == currentCandidate }) {
                state.cursor = position
            } else if !rest.isEmpty {
                state.cursor = ((state.cursor % rest.count) + rest.count) % rest.count
            } else {
                state.cursor = 0
            }
            state.kept.formIntersection(Set(pool.map(\.id)))
            state.count = min(max(2, state.count), min(4, pool.count))
            comparison = state
            refreshComparisonPhotos()
        } else if existing == nil, visualAutoCompare, pool.count >= 2 {
            startComparison(pool, source: .visualSimilarity, pinned: reference)
        }
    }

    func searchIndexUsage() async -> (count: Int, bytes: Int64) {
        let store = indexStore
        return await BackgroundTask.perform(priority: .utility) { store.usage() }
    }

    func clearSearchIndex() async throws {
        indexTask?.cancel()
        burstTask?.cancel()
        indexGeneration &+= 1
        searchIndexing = false
        searchProgress = nil
        burstProgress = nil
        needsBurstAnalysis = false
        analyticsDirty = true
        annotations = [:]
        semanticVectors = [:]
        featureVectors = [:]
        semanticQueryTask?.cancel()
        semanticQueryTask = nil
        semanticQuery = nil
        semanticQueryEncoding = false
        clearVisualState()
        lastSearchRebuild = nil
        setBursts([])
        let store = indexStore
        try await BackgroundTask.run(priority: .utility) { try store.clear() }
        refreshDerivedSources()
        rebuild(keeping: selected?.id, fallback: index)
    }

    func scheduleSemanticQuery() {
        semanticQueryTask?.cancel()
        semanticQueryTask = nil
        semanticQuery = nil
        semanticQueryEncoding = false
        guard let query = parsedSearch, let embedder = semantic.activeEmbedder,
              !query.semanticText.isEmpty else { return }
        let text = query.semanticText
        let negativeText = query.negativeSemanticText
        let expected = searchQuery
        semanticQueryEncoding = true
        semanticQueryTask = Task { [weak self] in
            let vector = await BackgroundTask.perform(priority: .userInitiated) { () -> [Float]? in
                guard let positive = try? embedder.encode(text: text) else { return nil }
                guard !negativeText.isEmpty, let negative = try? embedder.encode(text: negativeText) else {
                    return positive
                }
                return SemanticVectors.subtract(positive, negative)
            }
            guard let self, !Task.isCancelled else { return }
            guard self.searchQuery == expected, let vector, vector.count == embedder.spec.embeddingDim else {
                if self.searchQuery == expected { self.semanticQueryEncoding = false }
                return
            }
            self.semanticQuery = (text: text, vector: vector)
            self.semanticQueryEncoding = false
            self.rebuild(keeping: self.selected?.id, fallback: self.index)
        }
    }

    func startSearchIndex(cachedOnly: Bool = false) {
        indexTask?.cancel()
        indexGeneration &+= 1
        let generation = indexGeneration
        let embedder = semantic.activeEmbedder
        // Photos library assets are not indexed in the background: fetching every
        // iCloud thumbnail would download the whole library without user intent.
        let photos = (allPhotos + allDiscarded).filter { !$0.isPhotoLibraryAsset }
        let keptCount = allPhotos.filter { !$0.isPhotoLibraryAsset }.count
        let existing = annotations
        let existingVectors = semanticVectors
        let existingFeatures = featureVectors
        let store = indexStore
        let semanticModelID = embedder == nil ? nil : semantic.manifest.identifier
        guard !photos.isEmpty else {
            searchProgress = nil
            searchIndexing = false
            return
        }
        searchIndexing = true
        searchProgress = JobProgress(title: cachedOnly ? "读取搜索索引" : "建立搜索索引", total: photos.count,
                                     detail: embedder == nil ? "场景、文字、构图与连拍特征仅保存在本机" : "场景、文字、连拍特征与 AI 语义向量仅保存在本机")
        indexTask = BackgroundTask.launch(priority: .utility) { [weak self] in
            var annotationsBatch: [URL: SearchAnnotation] = [:]
            var vectorsBatch: [URL: [Float]] = [:]
            var featuresBatch: [URL: [Float]] = [:]
            var done = 0
            var bytesSinceTrim = 0
            for photo in photos {
                if Task.isCancelled { return }
                let url = photo.id
                let key = SearchIndexStore.key(for: url)
                var record = key.flatMap { store.load($0) }
                var annotation = existing[url] ?? record?.annotation
                var vector = existingVectors[url]
                var feature = existingFeatures[url] ?? record?.vector
                let expectedDimension = embedder?.spec.embeddingDim ?? 0
                let storedVectorMatches = semanticModelID != nil
                    && record?.semanticModel == semanticModelID
                    && record?.semanticVector?.count == expectedDimension
                let mayAnalyze = !cachedOnly && done < keptCount
                let needsVector = mayAnalyze && embedder != nil && vector == nil && !storedVectorMatches
                let needsAnnotation = mayAnalyze && annotation == nil
                var image: CGImage?
                if needsAnnotation || needsVector {
                    image = await self?.thumbnailImage(url)
                }
                var dirty = false
                if needsAnnotation {
                    let built: SearchIndexStore.Record
                    if let image {
                        built = await SearchAnnotationBuilder.build(from: image)
                    } else {
                        built = SearchIndexStore.Record()
                    }
                    if var merged = record {
                        merged.labels = built.labels
                        merged.text = built.text
                        merged.feature = built.feature
                        merged.dimension = built.dimension
                        record = merged
                    } else {
                        record = built
                    }
                    annotation = built.annotation
                    feature = record?.vector
                    dirty = true
                }
                if vector == nil, embedder != nil {
                    if storedVectorMatches, let savedVector = record?.semanticVector,
                       savedVector.count == expectedDimension {
                        vector = savedVector
                    } else if needsVector, let embedder, let image,
                              let embedded = try? embedder.encode(image: image),
                              embedded.count == expectedDimension {
                        var updated = record ?? SearchIndexStore.Record()
                        if record == nil, let annotation {
                            updated.labels = annotation.labels
                            updated.text = annotation.text
                        }
                        updated.semantic = SemanticVectors.data(embedded)
                        updated.semanticModel = semanticModelID
                        record = updated
                        vector = embedded
                        dirty = true
                    }
                }
                if dirty, let key, let record, let bytes = try? store.save(record, key: key) {
                    bytesSinceTrim += bytes
                    if bytesSinceTrim >= 32 << 20 {
                        store.trim()
                        bytesSinceTrim = 0
                    }
                }
                done += 1
                if let annotation, existing[url] != annotation {
                    annotationsBatch[url] = annotation
                }
                if let vector, existingVectors[url] != vector {
                    vectorsBatch[url] = vector
                }
                if let feature, existingFeatures[url] != feature {
                    featuresBatch[url] = feature
                }
                if annotationsBatch.count + vectorsBatch.count + featuresBatch.count >= 64 || done == photos.count || done.isMultiple(of: 128) {
                    let annotationPayload = annotationsBatch
                    let vectorPayload = vectorsBatch
                    let featurePayload = featuresBatch
                    annotationsBatch.removeAll(keepingCapacity: true)
                    vectorsBatch.removeAll(keepingCapacity: true)
                    featuresBatch.removeAll(keepingCapacity: true)
                    await self?.publishSearchBatch(annotationPayload, vectors: vectorPayload, features: featurePayload,
                                                   generation: generation, done: done, total: photos.count)
                    if Task.isCancelled { return }
                }
                if done.isMultiple(of: 4) { await Task.yield() }
            }
            if bytesSinceTrim > 0 { store.trim() }
            await self?.finishSearchIndexing(generation: generation)
        }
    }

    @MainActor
    func thumbnailImage(_ url: URL) async -> CGImage? {
        await cache.thumbnail(url)
    }

    func publishSearchBatch(_ batch: [URL: SearchAnnotation], vectors: [URL: [Float]],
                                    features: [URL: [Float]] = [:],
                                    generation: Int, done: Int, total: Int) async {
        guard generation == indexGeneration else { return }
        // Virtual bin entries keep their URLs. Skip only files sent to Finder
        // while the indexer was running.
        let batch = batch.filter { storage.sizes[$0.key] != nil }
        let vectors = vectors.filter { storage.sizes[$0.key] != nil }
        let features = features.filter { storage.sizes[$0.key] != nil }
        if !batch.isEmpty {
            annotations.merge(batch) { _, new in new }
            analyticsDirty = true
        }
        if !vectors.isEmpty {
            semanticVectors.merge(vectors) { _, new in new }
            if visualSearchActive {
                if visualReferenceVector == nil, let reference = visualReference,
                   let vector = semanticVectors[reference.id] {
                    visualReferenceVector = vector
                    visualSearching = false
                }
            }
        }
        if !features.isEmpty {
            featureVectors.merge(features) { _, new in new }
        }
        searchProgress = JobProgress(title: searchProgress?.title ?? "建立搜索索引", done: done, total: total,
                                     detail: semantic.isReady ? "场景、文字、连拍特征与 AI 语义向量仅保存在本机" : "场景、文字、构图与连拍特征仅保存在本机")
        guard !batch.isEmpty || !vectors.isEmpty, searchActive else { return }
        let now = ContinuousClock.now
        if done < total, let last = lastSearchRebuild,
           last.duration(to: now) < .milliseconds(300) { return }
        lastSearchRebuild = now
        if visualSearchActive { refreshVisualMatches(keeping: selected?.id, fallback: index) }
        else { indexContentsChanged() }
    }

    func finishSearchIndexing(generation: Int) async {
        guard generation == indexGeneration else { return }
        searchProgress = nil
        searchIndexing = false
        indexTask = nil
        lastSearchRebuild = nil
        if visualSearchActive { refreshVisualMatches(keeping: selected?.id, fallback: index) }
        else if searchActive { indexContentsChanged() }
        refreshDerivedSources()
        finishImportReads()
    }

    func finishImportReads() {
        guard !readingRatings, !searchIndexing else { return }
        guard needsBurstAnalysis else { return }
        needsBurstAnalysis = false
        scheduleBurstUpdate()
    }
}
