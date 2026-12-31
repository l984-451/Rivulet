// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  YearInReviewViews.swift
//  Rivulet
//
//  Year in Review for iPhone, iPad and Mac: the Home card and the pages. tvOS draws its own
//  (`YearInReviewCardCell`, `YearInReviewViewController`) from the same text below. Each app
//  passes its image view and presents the pages itself.
//

import SwiftUI

// MARK: - Text

extension YearInReview {
    static func hourName(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(.dateTime.hour())
    }

    static func dayName(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    /// When the first play was, after its episode's name for an episode.
    static func startedDetail(_ title: Title) -> String {
        var detail = title.date.map {
            String(localized: "\($0.formatted(.dateTime.month(.wide).day())) at \($0.formatted(date: .omitted, time: .shortened))")
        } ?? ""
        if let episode = title.detail { detail = String(localized: "“\(episode)”, \(detail)") }
        return detail
    }

    static func biggestDayDetail(_ day: Day) -> String {
        let hours = day.hours.formatted(.number.precision(.fractionLength(1)))
        return day.topTitle.map { String(localized: "\(hours) hours, mostly \($0)") } ?? String(localized: "\(hours) hours")
    }

    var watcherHeadline: String? {
        switch watchTime?.part {
        case .morning: String(localized: "You’re a morning watcher")
        case .afternoon: String(localized: "You’re an afternoon watcher")
        case .evening: String(localized: "You’re an evening watcher")
        case .lateNight: String(localized: "You’re a late-night watcher")
        case nil: nil
        }
    }

    var topMoviesHeadline: String? {
        guard let first = topMovies.first else { return nil }
        return first.plays > 1
            ? String(localized: "You watched \(first.name) \(first.plays) times")
            : String(localized: "Your favorite was \(first.name)")
    }

    var countsLine: String {
        [movieCount > 0 ? String(localized: "\(movieCount) movies") : nil,
         episodeCount > 0 ? String(localized: "\(episodeCount) episodes") : nil,
         songCount > 0 ? String(localized: "\(songCount) songs") : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

// MARK: - Session

/// A year with the server it came from, which its artwork is fetched from.
struct YearInReviewSession: Identifiable {
    let review: YearInReview
    /// Whose card it is: the Plex profile, or the Jellyfin or Emby user. Removal is kept per owner.
    let owner: String
    var id: String { "\(review.year)|\(owner)" }
    private let image: (String, Int, Int) -> URL?

    /// Plex: art values are server paths.
    init(review: YearInReview, serverURL: String, token: String, profileID: Int) {
        self.review = review
        owner = String(profileID)
        image = { PlexNetworkManager.shared.buildThumbnailURL(serverURL: serverURL, authToken: token, thumbPath: $0,
                                                              width: $1, height: $2) }
    }

    /// Jellyfin and Emby: art values are absolute URLs, sized by the provider.
    init(review: YearInReview, provider: any MediaProvider) {
        self.review = review
        owner = provider.sessionKey
        image = { path, width, height in URL(string: path).map { provider.imageURL($0, width: width, height: height) } }
    }

    func imageURL(_ path: String?, width: Int, height: Int) -> URL? {
        path.flatMap { image($0, width, height) }
    }

    /// What the pages will ask for, at the sizes they ask for it, so a host can load it ahead:
    /// full-screen backdrops (slow the first time, while the server scales them) and posters.
    var artwork: (backdrops: [URL], posters: [URL]) {
        ([review.firstPlay, review.topShow, review.topArtist].compactMap { imageURL($0?.art, width: 1920, height: 1080) },
         review.topMovies.compactMap { imageURL($0.poster, width: 520, height: 780) })
    }
}

// MARK: - Glow

/// The icon's colors moving behind the pages, standing in for tvOS's blurred welcome R.
struct YearInReviewGlow: View {
    var animates = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let dark = Color(red: 0.04, green: 0.03, blue: 0.08)
    private static let colors: [Color] = {
        let (cyan, violet) = (Color(red: 0.30, green: 0.85, blue: 0.95), Color(red: 0.55, green: 0.42, blue: 1.00))
        let (pink, amber) = (Color(red: 1.00, green: 0.45, blue: 0.72), Color(red: 1.00, green: 0.78, blue: 0.42))
        return [dark, violet, dark, cyan, pink, violet, dark, amber, dark]
    }()

    var body: some View {
        TimelineView(.animation(paused: !animates || reduceMotion)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5 + 0.15 * sin(t * 0.3)], [0.5 + 0.2 * sin(t * 0.4), 0.5 + 0.2 * cos(t * 0.35)],
                [1, 0.5 + 0.15 * cos(t * 0.27)],
                [0, 1], [0.5 + 0.15 * cos(t * 0.33), 1], [1, 1]
            ], colors: Self.colors)
        }
        .overlay(Color.black.opacity(0.3))
        .accessibilityHidden(true)
    }
}

// MARK: - Home card

extension View {
    /// Loads Home's Year in Review into `session` (`YearInReviewStore.home`).
    @available(tvOS, unavailable)
    func loadsYearInReview(into session: Binding<YearInReviewSession?>, when enabled: Bool) -> some View {
        modifier(YearInReviewLoader(session: session, enabled: enabled))
    }
}

@available(tvOS, unavailable)
private struct YearInReviewLoader: ViewModifier {
    @Binding var session: YearInReviewSession?
    let enabled: Bool
    @ObservedObject private var auth = PlexAuthManager.shared
    @ObservedObject private var profiles = PlexUserProfileManager.shared
    @AppStorage(EasterEggs.key) private var easterEggs = true

    func body(content: Content) -> some View {
        // The profile is part of the id: Plex Home profiles can share one token.
        let servers = MediaProviderRegistry.shared.secondaryProviders.map(\.sessionKey).joined(separator: ",")
        content.task(id: "\(enabled && easterEggs)|\(auth.selectedServerToken ?? "")|\(profiles.selectedUser?.id ?? 0)|\(servers)") {
            guard enabled, easterEggs, let year = YearInReview.year(showingOn: Date()) else {
                session = nil
                return
            }
            let found = await YearInReviewStore.home(year: year)
            guard !Task.isCancelled else { return }
            session = found.flatMap { YearInReviewStore.isRemoved($0) ? nil : $0 }
        }
    }
}

/// Home's Year in Review banner. `open` presents the pages; Remove from Home clears `session`.
@available(tvOS, unavailable)
struct YearInReviewCard: View {
    @Binding var session: YearInReviewSession?
    let margin: CGFloat
    let open: (YearInReviewSession) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        if let session { banner(session) }
    }

    private func banner(_ session: YearInReviewSession) -> some View {
        // 4:1 like tvOS's banner, never so short that the title crowds it.
        let height = min(max(120, width / 4), 260)
        return Button { open(session) } label: {
            ZStack(alignment: .leading) {
                YearInReviewGlow(animates: false)
                LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .leading,
                               endPoint: UnitPoint(x: 0.7, y: 0.5))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your \(String(session.review.year))")
                        .font(.system(size: height * 0.36, weight: .heavy))
                    Text("See what you watched this year")
                        .font(.subheadline.weight(.semibold))
                        .opacity(0.85)
                }
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, height * 0.2)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(.rect(cornerRadius: 16))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contextMenu {
            Button("Remove from Home", systemImage: "xmark", role: .destructive) {
                YearInReviewStore.remove(session)
                self.session = nil
            }
        }
        .padding(.horizontal, margin)
        #if DEBUG
        // `-YearInReviewOpen YES` opens the pages as soon as they load.
        .onAppear { if UserDefaults.standard.bool(forKey: "YearInReviewOpen") { open(session) } }
        #endif
    }
}

// MARK: - Pages

/// The pages, full screen on iPhone and iPad and in a sheet on the Mac. A tap on the right two
/// thirds, a swipe or an arrow key pages; going on from the last page closes.
@available(tvOS, unavailable)
struct YearInReviewPages<Art: View>: View {
    let session: YearInReviewSession
    /// The app's remote image view, filling the frame it is given.
    @ViewBuilder let art: (URL) -> Art
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @FocusState private var focused: Bool

    init(session: YearInReviewSession, @ViewBuilder art: @escaping (URL) -> Art) {
        self.session = session
        self.art = art
        #if DEBUG
        // `-YearInReviewPage N` opens on page N.
        let first = UserDefaults.standard.integer(forKey: "YearInReviewPage")
        _index = State(initialValue: min(max(first, 0), session.review.pages.count - 1))
        #endif
    }

    private var review: YearInReview { session.review }
    private var pages: [YearInReview.Page] { review.pages }

    var body: some View {
        GeometryReader { proxy in
            let m = Metrics(size: proxy.size)
            ZStack {
                YearInReviewGlow().ignoresSafeArea()
                page(pages[index], m)
                    .id(index)
                    .transition(.opacity)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(.rect)
            .onTapGesture { location in step(location.x < proxy.size.width / 3 ? -1 : 1) }
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                step(value.translation.width < 0 ? 1 : -1)
            })
            .overlay(alignment: .bottom) { dots.padding(.bottom, 16) }
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).padding(6)
                }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(Text("Close"))
                .padding(16)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.space) { step(1); return .handled }
    }

    private func step(_ by: Int) {
        let next = index + by
        if next == pages.count { return dismiss() }
        guard pages.indices.contains(next) else { return }
        withAnimation(.easeInOut(duration: 0.45)) { index = next }
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(pages.indices, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(i == index ? 1 : 0.4))
                    .frame(width: i == index ? 24 : 8, height: 8)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Pages

    @ViewBuilder
    private func page(_ page: YearInReview.Page, _ m: Metrics) -> some View {
        let year = String(review.year)
        switch page {
        case .intro:
            centered(eyebrow: nil, headline: String(localized: "Your \(year)"), size: 160,
                     detail: String(localized: "A look back at what you watched"), m)
        case .started(let title):
            titled(eyebrow: String(localized: "Your \(year) started with"), title: title.name,
                   detail: YearInReview.startedDetail(title), art: title.art, m)
        case .hours:
            hoursPage(m)
        case .topShow(let title):
            titled(eyebrow: String(localized: "Your top show"), title: title.name, detail: title.detail, art: title.art, m)
        case .topMovies:
            topMoviesPage(m)
        case .biggestDay(let day):
            centered(eyebrow: String(localized: "Your biggest day"), headline: YearInReview.dayName(day.date), size: 110,
                     detail: YearInReview.biggestDayDetail(day), m)
        case .whenYouWatch:
            whenYouWatchPage(m)
        case .topArtist(let title):
            titled(eyebrow: String(localized: "Your top artist"), title: title.name,
                   detail: String(localized: "\(title.plays) plays"), art: title.art, m)
        case .outro:
            centered(eyebrow: review.countsLine, headline: String(localized: "That was your \(year)"), size: 120,
                     detail: String(localized: "See you in \(String(review.year + 1))"), m)
        }
    }

    private func eyebrow(_ text: String) -> some View {
        Text(verbatim: text.uppercased()).font(.headline.weight(.bold)).opacity(0.72)
    }

    /// A title's page: its artwork full bleed (the glow when it has none), the text bottom leading.
    private func titled(eyebrow text: String, title: String, detail: String?, art path: String?, _ m: Metrics) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let url = session.imageURL(path, width: 1920, height: 1080) {
                Group {
                    art(url)
                    LinearGradient(stops: [.init(color: .black.opacity(0.88), location: 0), .init(color: .clear, location: 0.62)],
                                   startPoint: .leading, endPoint: .trailing)
                    LinearGradient(stops: [.init(color: .clear, location: 0.6), .init(color: .black.opacity(0.65), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .ignoresSafeArea()
            }
            VStack(alignment: .leading, spacing: 10) {
                eyebrow(text)
                Text(verbatim: title).font(m.heavy(132)).lineLimit(2).minimumScaleFactor(0.5)
                if let detail { Text(verbatim: detail).font(.title3.weight(.medium)).opacity(0.85) }
            }
            .padding(.horizontal, m.margin)
            .padding(.bottom, m.bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private func centered(eyebrow text: String?, headline: String, size: CGFloat, detail: String?, _ m: Metrics) -> some View {
        VStack(spacing: 12) {
            if let text { eyebrow(text) }
            Text(verbatim: headline).font(m.heavy(size)).lineLimit(2).minimumScaleFactor(0.5)
            if let detail { Text(verbatim: detail).font(.title2.weight(.semibold)).opacity(0.9) }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, m.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func hoursPage(_ m: Metrics) -> some View {
        let hours = review.hours
        let columns = [(hours.tv, String(localized: "hours of TV")), (hours.movies, String(localized: "hours of movies")),
                       (hours.music, String(localized: "hours of music"))]
            .filter { $0.0 >= 1 }
        return VStack(spacing: 60 * m.scale) {
            VStack(spacing: 4) {
                eyebrow(String(localized: "In \(String(review.year)) you watched"))
                Text(verbatim: Int(hours.video.rounded()).formatted()).font(m.heavy(260))
                Text("hours of movies and TV").font(.title2.weight(.semibold)).opacity(0.9)
            }
            HStack(spacing: max(28, 140 * m.scale)) {
                ForEach(columns, id: \.1) { value, name in
                    VStack(spacing: 4) {
                        Text(verbatim: Int(value.rounded()).formatted()).font(m.bold(72))
                        Text(verbatim: name).font(.subheadline.weight(.semibold)).opacity(0.72)
                    }
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .multilineTextAlignment(.center)
        .padding(.horizontal, m.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func topMoviesPage(_ m: Metrics) -> some View {
        // Three across on a phone, where five would be too small to read.
        let movies = Array(review.topMovies.prefix(m.size.width < 600 ? 3 : YearInReview.topMovieCount))
        let gap = max(12, 60 * m.scale)
        let room = m.size.width - 2 * m.margin - gap * CGFloat(max(movies.count - 1, 0))
        let width = min(260, room / CGFloat(max(movies.count, 1)))
        return VStack(spacing: 12) {
            eyebrow(String(localized: "Your top movies"))
            if let headline = review.topMoviesHeadline {
                Text(verbatim: headline).font(m.heavy(64)).lineLimit(2).minimumScaleFactor(0.5)
            }
            HStack(alignment: .top, spacing: gap) {
                ForEach(movies.indices, id: \.self) { i in
                    let movie = movies[i]
                    VStack(spacing: 6) {
                        Group {
                            if let url = session.imageURL(movie.poster, width: 520, height: 780) {
                                art(url)
                            } else {
                                Color.white.opacity(0.1)
                            }
                        }
                        .frame(width: width, height: width * 1.5)
                        .clipShape(.rect(cornerRadius: 10))
                        Text(verbatim: movie.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("\(movie.plays) plays").font(.caption.weight(.medium)).opacity(0.68)
                    }
                    .frame(width: width)
                }
            }
            .padding(.top, 30 * m.scale)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, m.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func whenYouWatchPage(_ m: Metrics) -> some View {
        let peakHour = review.watchTime?.peakHour ?? 0
        let peak = CGFloat(max(review.playsByHour.max() ?? 1, 1))
        let chartWidth = min(m.size.width - 2 * m.margin, 1500)
        let barWidth = chartWidth / (24 + 23 * 0.36)
        let chartHeight = max(120, 380 * m.scale)
        let radius = barWidth * 0.14
        return VStack(spacing: 12) {
            eyebrow(String(localized: "When you watch"))
            if let headline = review.watcherHeadline {
                Text(verbatim: headline).font(m.heavy(96)).lineLimit(2).minimumScaleFactor(0.5)
            }
            Text("Your busiest hour is \(YearInReview.hourName(peakHour)).").font(.title3.weight(.medium)).opacity(0.85)
            HStack(alignment: .bottom, spacing: barWidth * 0.36) {
                ForEach(review.playsByHour.indices, id: \.self) { hour in
                    UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)
                        .fill(.white.opacity(hour == peakHour ? 1 : 0.32))
                        .frame(width: barWidth,
                               height: max(4, chartHeight * CGFloat(review.playsByHour[hour]) / peak))
                        // One tick under every sixth bar: 12 AM, 6 AM, 12 PM, 6 PM.
                        .overlay(alignment: .bottom) {
                            if hour % 6 == 0 {
                                Text(verbatim: YearInReview.hourName(hour))
                                    .font(.caption.weight(.semibold)).opacity(0.6)
                                    .fixedSize()
                                    .offset(y: 24)
                            }
                        }
                }
            }
            .frame(height: chartHeight, alignment: .bottom)
            .padding(.top, 40 * m.scale)
            .padding(.bottom, 24)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, m.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// tvOS's 1920-point layout scaled to the space, full size from 1200 points across.
    private struct Metrics {
        let size: CGSize
        var scale: CGFloat { min(size.width / 1200, size.height / 800, 1) }
        var margin: CGFloat { max(24, 120 * scale) }
        /// Clear of the page dots.
        var bottom: CGFloat { max(56, 170 * scale) }
        func heavy(_ tvSize: CGFloat) -> Font { .system(size: max(28, tvSize * scale), weight: .heavy) }
        func bold(_ tvSize: CGFloat) -> Font { .system(size: max(22, tvSize * scale), weight: .bold) }
    }
}
