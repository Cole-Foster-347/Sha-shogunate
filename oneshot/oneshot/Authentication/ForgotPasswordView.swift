import SwiftUI

/// Forgot password view for requesting password reset
struct ForgotPasswordView: View {
    @EnvironmentObject var authService: AuthService
    @Environment(\.dismiss) var dismiss: DismissAction

    @State private var email = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showSuccess = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Icon
                    Image(systemName: "key.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(.uchicagoMaroon.gradient)
                        .padding(.top, 48)

                    // Header
                    VStack(spacing: 8) {
                        Text(Copy.Auth.ForgotPassword.title)
                            .font(.title.bold())

                        Text(Copy.Auth.ForgotPassword.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }

                    // Email field
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Copy.Auth.email)
                            .font(.subheadline.bold())
                            .foregroundStyle(.secondary)

                        TextField(Copy.Auth.emailPlaceholder, text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding()
                            .background(Color(.systemGray6))
                            .clipShape(RoundedRectangle(cornerRadius: 12))

                        if !email.isEmpty && !authService.isValidEmail(email) {
                            Text(Copy.Auth.invalidEmail)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 24)

                    // Error message
                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }

                    // Send reset link button
                    Button {
                        Task {
                            await sendResetLink()
                        }
                    } label: {
                        if isLoading {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .frame(maxWidth: .infinity)
                                .padding()
                        } else {
                            Text(Copy.Auth.ForgotPassword.sendLink)
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding()
                        }
                    }
                    .background(.uchicagoMaroon.gradient)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .disabled(isLoading || !isFormValid)
                    .opacity(isFormValid ? 1.0 : 0.6)
                    .padding(.horizontal, 24)

                    Spacer()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Copy.Auth.cancel) {
                        dismiss()
                    }
                }
            }
            .alert(Copy.Auth.checkEmailTitle, isPresented: $showSuccess) {
                Button(Copy.Auth.ok) {
                    dismiss()
                }
            } message: {
                Text(Copy.Auth.ForgotPassword.sentMessage)
            }
        }
    }

    // MARK: - Computed Properties

    private var isFormValid: Bool {
        !email.isEmpty && authService.isValidEmail(email)
    }

    // MARK: - Actions

    private func sendResetLink() async {
        errorMessage = nil
        isLoading = true

        do {
            try await authService.sendPasswordReset(email: email)
            showSuccess = true

        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }
}

#Preview {
    ForgotPasswordView()
        .environmentObject(AuthService())
}
