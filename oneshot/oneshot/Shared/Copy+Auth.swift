import Foundation

/// Placeholder copy for the welcome + auth screens (not in §9).
extension Copy {
    static let appName = "Roomeet"
}

extension Copy.Auth {
    // Shared across Login / SignUp / ForgotPassword
    static let email = "Email"
    static let emailPlaceholder = "email@example.com"
    static let password = "Password"
    static let signIn = "Sign In"
    static let createAccount = "Create Account"
    static let or = "OR"
    static let continueWithGoogle = "Continue with Google"
    static let checkEmailTitle = "Check Your Email"
    static let ok = "OK"
    static let cancel = "Cancel"

    enum Login {
        static let title = "Welcome Back"
        static let subtitle = "Sign in to continue"
        static let forgotPassword = "Forgot Password?"
    }

    enum SignUp {
        static let subtitle = "Join thousands of double daters"
        static let passwordPlaceholder = "At least 8 characters"
        static let passwordTooShort = "Password must be at least 8 characters"
        static let confirmPassword = "Confirm Password"
        static let confirmPlaceholder = "Re-enter password"
        static let passwordMismatch = "Passwords don't match"
        static let agreeToTerms = "I agree to the Terms of Service and Privacy Policy"
        static let confirmationSent = "We've sent you a confirmation email. Please check your inbox and click the link to verify your account."
    }

    enum ForgotPassword {
        static let title = "Reset Password"
        static let subtitle = "Enter your email and we'll send you a link to reset your password"
        static let sendLink = "Send Reset Link"
        static let sentMessage = "If an account exists with that email, we've sent you a password reset link. Please check your inbox."
    }
}
