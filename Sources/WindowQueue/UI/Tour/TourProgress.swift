import Foundation

/// The page an unfinished tour is on, so that it goes on from there after a restart, such as the one
/// macOS asks for when Screen Recording is granted.
struct TourProgress {
    var defaults: UserDefaults = .standard

    /// The page the tour was on when the app went away; nil when it was closed or never opened.
    var page: TourPage? { (defaults.object(forKey: Self.key) as? Int).flatMap(TourPage.init) }

    func note(_ page: TourPage) { defaults.set(page.rawValue, forKey: Self.key) }

    func clear() { defaults.removeObject(forKey: Self.key) }

    private static let key = "unfinishedTourPage.v1"

    /// The page to open the tour at when the app starts, if at all.
    func pageAtLaunch(completed: Bool) -> TourPage? { page ?? (completed ? nil : .welcome) }
}
