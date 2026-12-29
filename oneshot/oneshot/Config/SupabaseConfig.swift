import Foundation
import Supabase

/// Supabase client configuration and singleton
@MainActor
class SupabaseConfig {
    // MARK: - Singleton

    static let shared = SupabaseConfig()

    // MARK: - Properties

    /// The Supabase client instance
    let client: SupabaseClient

    // MARK: - Initialization

    private init() {
        // Validate environment configuration
        _ = AppEnvironment.validate()

        // Create Supabase client with configuration
        guard let url = URL(string: AppEnvironment.supabaseURL) else {
            fatalError("Invalid Supabase URL in Environment.swift")
        }

        // Create Supabase client with auth configuration
        self.client = SupabaseClient(
            supabaseURL: url,
            supabaseKey: AppEnvironment.supabaseAnonKey,
            options: SupabaseClientOptions(
                auth: .init(
                    autoRefreshToken: true,
                    emitLocalSessionAsInitialSession: true // Opt-in to new behavior
                )
            )
        )

        print("✅ Supabase client initialized")
    }
}

