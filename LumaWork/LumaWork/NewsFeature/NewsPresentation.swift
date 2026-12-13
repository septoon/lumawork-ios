import CoreText
import SwiftUI
import UIKit

enum NewsDateLabels {
    static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Сегодня" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Вчера" }
        let style = Date.FormatStyle(locale: Locale(identifier: "ru_RU"), calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.wide)
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }

    static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

enum NewsText {
    private static let unorderedListMarker = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]*)[-+*](?=[ \t])"#
    )

    static func display(_ source: String, links: Bool = true) -> AttributedString {
        let text = unorderedListMarker.stringByReplacingMatches(
            in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "$1•"
        )
        // Inline parsing keeps the original line breaks and list structure.
        var result = (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
        let disabledLinks = result.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let address = run.link, !links || url(address.absoluteString) == nil else { return nil }
            return run.range
        }
        for range in disabledLinks { result[range].link = nil }
        return result
    }

    static func url(_ address: String) -> URL? {
        guard !address.contains(where: \.isWhitespace), let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil else { return nil }
        return url
    }

    static func linkMarkup(label: String, address: String) -> String? {
        guard let target = url(address.trimmingCharacters(in: .whitespacesAndNewlines)),
              !label.allSatisfy(\.isWhitespace), !label.contains(where: \.isNewline) else { return nil }
        let escaped = label
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        return "[\(escaped)](<\(target.absoluteString)>)"
    }

    // Admin detail responses omit textPreview. Use the same presentation rules for live edits.
    static func preview(_ text: String) -> String {
        let lines = String(display(text, links: false).characters)
            .components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        let firstLines = lines.prefix(2).joined(separator: " ")
        guard lines.count > 2 || firstLines.count > 280 else { return firstLines }
        let prefix = firstLines.prefix(279)
        if firstLines.count > 279, firstLines.dropFirst(279).first?.isWhitespace == false,
           let space = prefix.lastIndex(of: " "),
           prefix.distance(from: space, to: prefix.endIndex) < 100 {
            return String(prefix[..<space]) + "…"
        }
        return prefix.trimmingCharacters(in: .whitespaces) + "…"
    }
}

struct NewsCoverImage: View {
    let image: UIImage?
    var ratio = 16.0 / 9.0
    var cropped = true

    var body: some View {
        Rectangle()
            .fill(AppTheme.ink.opacity(0.06))
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                if let image {
                    GeometryReader { geometry in
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: cropped ? .fill : .fit)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

struct NewsCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    static let cornerRadius: CGFloat = 20
    let headline: String
    let publishedAt: Date?
    var hasCover = false
    var image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasCover {
                NewsCoverImage(image: image)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(headline)
                    .font(.title2.bold())
                    .foregroundStyle(AppTheme.ink)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
                    .padding(.bottom, publishedAt == nil ? 16 : 14)
                    .accessibilityAddTraits(.isHeader)

                if let publishedAt {
                    TimelineView(.everyMinute) { context in
                        HStack {
                            Text(NewsDateLabels.day(publishedAt, now: context.date))
                            Spacer()
                            Text(NewsDateLabels.time(publishedAt))
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.mutedTint)
                    }
                    .padding(.bottom, 14)
                }
            }
            .padding(.horizontal, 15)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardSurface, in: .rect(cornerRadius: Self.cornerRadius))
        .clipShape(.rect(cornerRadius: Self.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius)
                .strokeBorder(AppTheme.ink.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contentShape(.rect(cornerRadius: Self.cornerRadius))
        .accessibilityElement(children: .combine)
    }
}

struct NewsArticleContent: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String?
    let text: String
    let image: UIImage?
    let coverRatio: Double?
    var edgeToEdgeCover = false
    @ScaledMetric(relativeTo: .body) private var lineSpacing = 4.0

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let coverRatio {
                NewsCoverImage(image: image, ratio: coverRatio, cropped: false)
                    .overlay(alignment: .top) {
                        if edgeToEdgeCover {
                            LinearGradient(
                                colors: [(colorScheme == .dark ? Color.black : .white).opacity(0.55), .clear],
                                startPoint: .top, endPoint: .bottom
                            )
                            .frame(height: 100)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let coverTitle {
                            Text(coverTitle)
                                .font(.largeTitle.bold())
                                .foregroundStyle(.white)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, 20)
                                .padding(.bottom, 18)
                                .padding(.top, 30)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background {
                                    LinearGradient(
                                        colors: [.clear, .black.opacity(0.76)],
                                        startPoint: .top, endPoint: .bottom
                                    )
                                    .allowsHitTesting(false)
                                }
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 14) {
                if let title, coverTitle == nil {
                    Text(title)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                }
                if !text.isEmpty {
                    NewsArticleText(text: text, lineSpacing: lineSpacing)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 25)
        }
        .foregroundStyle(AppTheme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var coverTitle: String? { edgeToEdgeCover && coverRatio != nil ? title : nil }
}

private struct NewsArticleText: UIViewRepresentable {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let text: String
    let lineSpacing: CGFloat

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.linkTextAttributes = [
            .foregroundColor: UIColor(AppTheme.primaryTint),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        view.accessibilityIdentifier = "news-article-text"
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateUIView(_ view: UITextView, context: Context) {
        let category = UIContentSizeCategory(dynamicTypeSize)
        let coordinator = context.coordinator
        guard coordinator.category != category || coordinator.lineSpacing != lineSpacing
                || !coordinator.text.utf8.elementsEqual(text.utf8) else { return }

        let font = UIFont.preferredFont(
            forTextStyle: .body,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
        view.attributedText = NewsArticleTypography.render(text, font: font, color: UIColor(AppTheme.ink), lineSpacing: lineSpacing)

        coordinator.text = text
        coordinator.category = category
        coordinator.lineSpacing = lineSpacing
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    final class Coordinator {
        var text = ""
        var category: UIContentSizeCategory?
        var lineSpacing: CGFloat?
    }
}

enum NewsArticleTypography {
    static func render(_ text: String, font: UIFont, color: UIColor, lineSpacing: CGFloat) -> NSAttributedString {
        let rendered = NewsText.display(text)
        let attributes = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        for run in rendered.runs {
            var traits = font.fontDescriptor.symbolicTraits
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { traits.insert(.traitBold) }
            if run.inlinePresentationIntent?.contains(.emphasized) == true { traits.insert(.traitItalic) }
            let runFont = font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: font.pointSize) }
            var style: [NSAttributedString.Key: Any] = [
                .font: runFont ?? font, .foregroundColor: color, .paragraphStyle: paragraph
            ]
            if let link = run.link { style[.link] = link }
            attributes.append(NSAttributedString(string: String(rendered[run.range].characters), attributes: style))
        }

        #if targetEnvironment(simulator)
        if let descriptor = simulatorEmojiFont {
            let emojiFont = CTFontCreateWithFontDescriptor(descriptor, font.pointSize, nil)
            var location = 0
            for character in attributes.string {
                let length = character.utf16.count
                let scalars = character.unicodeScalars
                if !scalars.contains(where: { $0.value == 0xFE0E }),
                   scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x20E3 }) {
                    attributes.addAttribute(.font, value: emojiFont, range: NSRange(location: location, length: length))
                }
                location += length
            }
        }
        #endif
        return attributes
    }

    #if targetEnvironment(simulator)
    // Some simulator runtimes reference the old emoji path although their native font is in CoreAddition.
    private static let simulatorEmojiFont: CTFontDescriptor? = {
        guard let root = ProcessInfo.processInfo.environment["SIMULATOR_ROOT"] else { return nil }
        let fonts = URL(fileURLWithPath: root).appending(path: "System/Library/Fonts")
        let usualFont = fonts.appending(path: "Core/AppleColorEmoji.ttc")
        guard !FileManager.default.fileExists(atPath: usualFont.path) else { return nil }
        let nativeFont = fonts.appending(path: "CoreAddition/AppleColorEmoji-160px.ttc")
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(nativeFont as CFURL) as? [CTFontDescriptor]
        return descriptors?.first { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String == "AppleColorEmoji" }
    }()
    #endif
}
