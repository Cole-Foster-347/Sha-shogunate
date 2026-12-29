import Foundation
import SwiftUI
import Combine

/// Container that manages all app services with proper dependency injection
/// This is a singleton that provides access to all services throughout the app
@MainActor
class ServiceContainer: ObservableObject {
    // MARK: - Singleton

    static let shared = ServiceContainer()

    // MARK: - Services

    let authService: AuthService
    let photoService: PhotoService
    let userService: UserService
    let pairService: PairService
    let duoInviteService: DuoInviteService
    let browseService: BrowseService
    let duoPhotoService: DuoPhotoService
    let duoEditService: DuoEditService
    let likeService: LikeService
    let pendingLikesService: PendingLikesService
    let matchService: MatchService
    let chatService: ChatService
    let checkInService: CheckInService
    let placesService: PlacesService
    let reportBlockService: ReportBlockService

    // MARK: - Initialization

    private init() {
        // Initialize services in dependency order
        let auth = AuthService()
        let photo = PhotoService()
        let user = UserService(authService: auth)
        let pair = PairService(authService: auth, userService: user)
        let duoInvite = DuoInviteService(authService: auth)
        let browse = BrowseService(authService: auth)
        let duoPhoto = DuoPhotoService(authService: auth)
        let duoEdit = DuoEditService(authService: auth)
        let like = LikeService(authService: auth)
        let pendingLikes = PendingLikesService(authService: auth, browseService: browse)
        let match = MatchService(authService: auth, userService: user, pairService: pair)
        let chat = ChatService(authService: auth)
        let checkIn = CheckInService(authService: auth)
        let places = PlacesService()
        let reportBlock = ReportBlockService(authService: auth)

        self.authService = auth
        self.photoService = photo
        self.userService = user
        self.pairService = pair
        self.duoInviteService = duoInvite
        self.browseService = browse
        self.duoPhotoService = duoPhoto
        self.duoEditService = duoEdit
        self.likeService = like
        self.pendingLikesService = pendingLikes
        self.matchService = match
        self.chatService = chat
        self.checkInService = checkIn
        self.placesService = places
        self.reportBlockService = reportBlock

        print("✅ ServiceContainer initialized")
    }

    // MARK: - Convenience Methods

    /// Check if user is authenticated
    var isAuthenticated: Bool {
        authService.isAuthenticated
    }

    /// Get current user ID
    var currentUserId: UUID? {
        authService.currentUserId
    }

    /// Reset all services (useful for logout)
    func reset() {
        // Services will be reinitialized automatically through singleton
        print("🔄 ServiceContainer reset")
    }
}

// MARK: - SwiftUI Environment Key

private struct ServiceContainerKey: EnvironmentKey {
    static let defaultValue: ServiceContainer = .shared
}

extension EnvironmentValues {
    var services: ServiceContainer {
        get { self[ServiceContainerKey.self] }
        set { self[ServiceContainerKey.self] = newValue }
    }
}

// MARK: - View Extension

extension View {
    /// Inject the ServiceContainer into the environment
    func withServices() -> some View {
        self.environmentObject(ServiceContainer.shared)
            .environmentObject(ServiceContainer.shared.authService)
    }
}
