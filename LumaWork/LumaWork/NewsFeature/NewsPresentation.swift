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
    // Match link syntax separately from markup so raw HTML remains literal.
    private static let tokens = try! NSRegularExpression(
        pattern: #"<[!/?A-Za-z][^>\r\n]*>|\[((?:\\.|[^\[\]\\\r\n]|\[[^\[\]\r\n]*\])+)\]\((<?(?:\\.|[^()\s\\<>]|\([^()\s]*\))+>?)\)|(?<![\p{L}\p{N}_@])https?://[^\s<>"\u0000-\u001F]+"#,
        options: [.caseInsensitive]
    )

    static func display(_ source: String, links: Bool = true) -> AttributedString {
        var result = AttributedString()
        var end = source.startIndex
        for match in tokens.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range, in: source) else { continue }
            result += AttributedString(String(source[end..<range.lowerBound]))
            let token = String(source[range])
            if let labelRange = Range(match.range(at: 1), in: source),
               let addressRange = Range(match.range(at: 2), in: source) {
                var address = String(source[addressRange])
                if address.hasPrefix("<"), address.hasSuffix(">") {
                    address = String(address.dropFirst().dropLast())
                }
                result += span(String(source[labelRange]), address: links ? address : nil)
            } else if token.hasPrefix("<") {
                result += AttributedString(token)
            } else {
                let address = bareAddress(token)
                result += span(address, address: links ? address : nil)
                result += AttributedString(String(token.dropFirst(address.count)))
            }
            end = range.upperBound
        }
        result += AttributedString(String(source[end...]))
        return result
    }

    static func url(_ address: String) -> URL? {
        guard let url = URL(string: address, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return url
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

    private static func span(_ label: String, address: String?) -> AttributedString {
        var span = AttributedString(label)
        if let address, let url = url(address) { span.link = url }
        return span
    }

    private static func bareAddress(_ value: String) -> String {
        var address = value[...]
        for (open, close) in [("(", ")"), ("[", "]"), ("{", "}")] {
            let surplus = address.filter { String($0) == close }.count - address.filter { String($0) == open }.count
            if surplus <= 0 { continue }
            while let last = address.last, ".,;:!?".contains(last) { address = address.dropLast() }
            for _ in 0..<surplus where address.last.map(String.init) == close { address = address.dropLast() }
        }
        while let last = address.last, ".,;:!?".contains(last) { address = address.dropLast() }
        return String(address)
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
        let attributes = NSMutableAttributedString(attributedString: NSAttributedString(NewsText.display(text)))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        attributes.addAttributes([
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph
        ], range: NSRange(location: 0, length: attributes.length))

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
