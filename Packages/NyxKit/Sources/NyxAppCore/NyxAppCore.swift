// NyxAppCore is the composition root: nyx-android's `NyxChat`, its Hilt modules (`di/*.kt`),
// `MainActivity`, `AppContent`, `MainNavigation` and `MainScreen`. It builds the app's objects
// (`AppContainer`) and the session's, once the PIN has opened the key gate (`SessionContainer`),
// routes between the screens (`AppRouter`), hosts the app-wide modals (`GlobalModalManager`) and
// turns the system's callbacks (launch, scene phase, notification taps, APNs) into the modules'
// calls (`AppDelegate`).
