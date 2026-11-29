import SwiftUI

struct AccountDeletionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let sessionStore: AppSessionStore

    @State private var email = ""
    @State private var isDeleting = false
    @State private var errorMessage: String?

    private let keyRows = ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm", "@._+-'"]

    private var canDelete: Bool {
        !email.isEmpty && email == sessionStore.session?.user.email.lowercased() && !isDeleting
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Аккаунт и связанные с ним данные LumaWork будут удалены. Восстановить их не получится.")
                    Text("Введите вручную почту, привязанную к аккаунту.")
                        .foregroundStyle(.secondary)
                    Text(verbatim: email.isEmpty ? "Почта аккаунта" : email)
                        .font(.body.monospaced())
                        .foregroundStyle(email.isEmpty ? Color.secondary : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("Почта для подтверждения")
                        .accessibilityValue(email)
                    keyboard
                        .disabled(isDeleting)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    Button(role: .destructive, action: deleteAccount) {
                        HStack {
                            if isDeleting { ProgressView() }
                            Text("Удалить аккаунт и данные")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(!canDelete)
                }
                .frame(maxWidth: 480)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Удаление аккаунта")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                        .disabled(isDeleting)
                }
            }
        }
        .interactiveDismissDisabled(isDeleting)
    }

    // The confirmation accepts only taps on these keys, so it has no text input,
    // system keyboard, clipboard actions or autofill.
    private var keyboard: some View {
        VStack(spacing: 5) {
            ForEach(keyRows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(Array(row), id: \.self) { character in
                        key(String(character), accessibilityLabel: String(character)) {
                            guard email.count < 254 else { return }
                            email.append(character)
                            errorMessage = nil
                        }
                    }
                    if row == keyRows.last {
                        key("⌫", accessibilityLabel: "Удалить символ") {
                            if !email.isEmpty { email.removeLast() }
                            errorMessage = nil
                        }
                    }
                }
            }
        }
    }

    private func key(_ title: String, accessibilityLabel: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.body.monospaced())
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private func deleteAccount() {
        guard canDelete else { return }
        isDeleting = true
        errorMessage = nil
        Task {
            defer { isDeleting = false }
            do {
                try await sessionStore.deleteAccount(confirmationEmail: email)
                dismiss()
            } catch {
                errorMessage = appUserFacingErrorMessage(error, showsNetworkBanner: false)
            }
        }
    }
}
