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
    let duoInviteService: DuoInviteService
    let browseService: BrowseService
    let duoPhotoService: DuoPhotoService
    let duoEditService: DuoEditService
    let likeService: LikeService
    let pendingLikesService: PendingLikesService
    let matchService: MatchService
    let chatService: ChatService
    let checkInService: CheckInService
    let reportBlockService: ReportBlockService
    let duoService: DuoService

    // MARK: - Initialization

    private init() {
        // Initialize services in dependency order
        let auth = AuthService()
        let duoInvite = DuoInviteService(authService: auth)
        let browse = BrowseService(authService: auth)
        let duoPhoto = DuoPhotoService(authService: auth)
        let duoEdit = DuoEditService(authService: auth)
        let like = LikeService(authService: auth)
        let pendingLikes = PendingLikesService(authService: auth, browseService: browse)
        let match = MatchService(authService: auth)
        let chat = ChatService(authService: auth)
        let checkIn = CheckInService(authService: auth)
        let reportBlock = ReportBlockService(authService: auth)
        let duo = DuoService(authService: auth, duoPhotoService: duoPhoto)

        self.authService = auth
        self.duoInviteService = duoInvite
        self.browseService = browse
        self.duoPhotoService = duoPhoto
        self.duoEditService = duoEdit
        self.likeService = like
        self.pendingLikesService = pendingLikes
        self.matchService = match
        self.chatService = chat
        self.checkInService = checkIn
        self.reportBlockService = reportBlock
        self.duoService = duo

        print("✅ ServiceContainer initialized")
    }
}
