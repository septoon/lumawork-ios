import SwiftUI
import UIKit

struct VehiclePlateTextField: UIViewRepresentable {
    @Binding var text: String
    let canAdvance: Bool
    let onAdvance: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.placeholder = "А123ВС 00"
        field.accessibilityLabel = "Государственный номер"
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartInsertDeleteType = .no
        field.returnKeyType = .next
        let bodyFont = UIFont.preferredFont(forTextStyle: .body)
        field.font = bodyFont.fontDescriptor.withDesign(.monospaced).map { UIFont(descriptor: $0, size: 0) } ?? bodyFont
        field.adjustsFontForContentSizeCategory = true
        field.textColor = UIColor(named: "AppInk") ?? .label
        field.tintColor = UIColor(named: "AppPrimaryTint") ?? .systemBlue
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.inputView = VehiclePlateKeyboard(
            onKey: { [weak field, weak coordinator = context.coordinator] replacement in
                guard let field else { return }
                coordinator?.editSelection(in: field, replacement: replacement)
            },
            onAdvance: { [weak coordinator = context.coordinator] in coordinator?.advance() }
        )
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
        (field.inputView as? VehiclePlateKeyboard)?.nextButton.isEnabled = canAdvance
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: uiView.intrinsicContentSize.height)
    }

    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        field.resignFirstResponder()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: VehiclePlateTextField

        init(parent: VehiclePlateTextField) {
            self.parent = parent
        }

        func advance() {
            guard parent.canAdvance else { return }
            parent.onAdvance()
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            advance()
            return false
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            applyEdit(to: textField, range: range, replacement: string)
            return false
        }

        func editSelection(in field: UITextField, replacement: String) {
            guard let selection = field.selectedTextRange else { return }
            let start = field.offset(from: field.beginningOfDocument, to: selection.start)
            let end = field.offset(from: field.beginningOfDocument, to: selection.end)
            let lowerBound = replacement.isEmpty && start == end ? max(0, start - 1) : start
            applyEdit(to: field, range: NSRange(location: lowerBound, length: end - lowerBound), replacement: replacement)
        }

        private func applyEdit(to textField: UITextField, range: NSRange, replacement: String) {
            guard let edit = VehicleInputValidation.editPlate(textField.text ?? "", range: range, replacement: replacement) else { return }
            textField.text = edit.text
            if let position = textField.position(from: textField.beginningOfDocument, offset: edit.cursor) {
                textField.selectedTextRange = textField.textRange(from: position, to: position)
            }
            parent.text = edit.text
        }
    }
}

private final class VehiclePlateKeyboard: UIInputView {
    let nextButton = UIButton(type: .system)

    init(onKey: @escaping (String) -> Void, onAdvance: @escaping () -> Void) {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 224), inputViewStyle: .keyboard)
        let rows = UIStackView()
        rows.axis = .vertical
        rows.distribution = .fillEqually
        rows.spacing = 6
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            rows.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            rows.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])

        let digits = VehicleInputValidation.plateDigits
        let letters = VehicleInputValidation.plateLetters
        let keys = [digits.prefix(5), digits.suffix(5), letters.prefix(6), letters.suffix(6)]
        for (index, keysInRow) in keys.enumerated() {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 6
            for character in keysInRow {
                let key = UIButton(type: .system)
                configure(key, title: String(character), label: nil) { onKey(String(character)) }
                row.addArrangedSubview(key)
            }
            if index == 0 {
                let delete = UIButton(type: .system)
                configure(delete, image: "delete.left", label: "Удалить символ") { onKey("") }
                row.addArrangedSubview(delete)
            } else if index == 1 {
                configure(nextButton, image: "arrow.right", label: "Далее", action: onAdvance)
                row.addArrangedSubview(nextButton)
            }
            rows.addArrangedSubview(row)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func configure(
        _ button: UIButton,
        title: String? = nil,
        image: String? = nil,
        label: String?,
        action: @escaping () -> Void
    ) {
        var config = UIButton.Configuration.gray()
        config.title = title
        config.image = image.flatMap { UIImage(systemName: $0) }
        config.baseForegroundColor = .label
        button.configuration = config
        button.accessibilityLabel = label ?? title
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}
