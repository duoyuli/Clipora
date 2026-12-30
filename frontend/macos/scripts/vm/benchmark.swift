// Inserted into both temporary UIRunner builds after their VM guard.
if mode == "benchmark" {
    nsapp.finishLaunching()
    let shelf = app.shelfController
    shelf.show()
    spin(0.35)
    let sv = shelf.shelfView
    let rail = sv.railView
    let clip = sv.railScroll.contentView
    let dir = app.store.paths.attachmentsDirectory
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var samples = [ClipItem]()
    for i in 0..<12000 {
        let text = "合成文本 \(i) " + String(repeating: "Swift 横向滑动 ", count: 10)
        var item = ClipItem(id: "row-\(i)", kind: .text, title: text, plainText: text, previewText: text,
                            sourceName: "Finder", sourceBundleID: "com.apple.finder", contentHash: "\(i)")
        if i >= 11850 && i % 6 == 0 {
            item.kind = .image
            item.attachmentFile = "\(i).png"
            let url = dir.appendingPathComponent(item.attachmentFile!)
            if !FileManager.default.fileExists(atPath: url.path) {
                try autoreleasepool {
                    let png = makeSyntheticPNG(width: 3456, height: 2168)
                    try png.write(to: url)
                }
            }
        } else if i % 11 == 0 {
            item.kind = .richText
            item.attachmentFile = "sample.rtf"
        } else if i % 13 == 0 {
            item.kind = .link
            item.url = "https://example.org/\(i)"
        }
        samples.append(item)
    }
    try makeSyntheticRTF().rtf.write(to: dir.appendingPathComponent("sample.rtf"))
    sv.railScroll.isHidden = false
    rail.setItems(samples, selectedID: samples.last!.id, tokens: [], boards: [], app: app, shelf: sv)
    print("version",AppIdentity.version,"items",samples.count,"PNG",samples.filter{$0.kind == .image}.count,"3456x2168 viewport",clip.bounds,"scale",shelf.panel.backingScaleFactor)
    func rss() -> Int {
        var info = mach_task_basic_info()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info)/4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &size)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size)/1048576 : -1
    }
    for phase in ["cold","warm","reverse"] {
        var times = [Double]()
        var memory = [rss()]
        CardView.configurations = 0
        CardView.repetitions = 0
        let travel = Array(0...400) + Array((0..<400).reversed())
        for n in travel {
            autoreleasepool {
                let position = phase == "reverse" ? abs(n % 80 - 40) * 10 : n
                let x = rail.slot * (11850 + CGFloat(position) * 0.35)
                let start = CACurrentMediaTime()
                clip.scroll(to: NSPoint(x: x, y: 0))
                sv.railScroll.reflectScrolledClipView(clip)
                rail.updateVisibleCards()
                rail.layoutSubtreeIfNeeded()
                times.append(1000 * (CACurrentMediaTime() - start))
                if n % 20 == 0 { memory.append(rss()) }
                spin(0.003)
            }
        }
        spin(0.7)
        times.sort()
        print(phase,"samples",times.count,"ms p50 p95 p99 max",times[400],times[760],times[792],times.last!,
              "over16.67",times.filter{$0 > 16.67}.count,"configure",CardView.configurations,"repeat",CardView.repetitions,
              "RSS MiB start sampledPeak end",memory.first!,memory.max()!,rss(),"cards",rail.subviews.count)
        check(rail.subviews.count < 24 && rail.subviews.count > 5, "bounded cards")
        for card in rail.subviews.compactMap({$0 as? CardView}) {
            check(card.item?.id == samples[card.itemIndex].id, "reused index \(card.itemIndex)")
        }
        fflush(stdout)
    }
    // Outside timed intervals compare the bound image against a fresh ImageIO decode.
    for index in [11982, 11862, 11922, 11850] {
        clip.scroll(to: NSPoint(x: rail.slot * CGFloat(index), y: 0))
        rail.updateVisibleCards()
        let item = samples[index]
        check(waitUntil(4) { rail.cardView(for: item.id)?.previewBytes != nil }, "preview ready \(index)")
        let shown = rail.cardView(for: item.id)?.previewBytes
        MediaCache.shared.clear()
        let expected = CardView.freshPreview(item, app.store)
        check(expected != nil && shown == expected, "thumbnail bytes \(index)")
    }
    exit(0)
}
