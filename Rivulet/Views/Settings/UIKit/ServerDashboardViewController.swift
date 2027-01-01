// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  ServerDashboardViewController.swift
//  Rivulet
//
//  Settings > Servers > Dashboard (#798): every signed-in server's plays in progress as cards,
//  refreshed every five seconds while open. Menu closes it.
//

import Combine
import UIKit

final class ServerDashboardViewController: UIViewController, UICollectionViewDelegate {

    private let model = ServerDashboardModel(providers: { PersonalHomeRows.providers })
    private var updates: AnyCancellable?

    private let titleLabel = UILabel()
    private let sectionLabel = UILabel()
    private let loadLabel = UILabel()
    private let statusLabel = UILabel()
    private let emptyLabel = UILabel()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var plays: [String: ActivePlayback] = [:]
    /// More than one server answers, so each card names its server.
    private var namesServers = false

    private let bandwidthChart = DashboardChartView(title: String(localized: "Bandwidth"))
    private let cpuChart = DashboardChartView(title: "CPU")
    private let ramChart = DashboardChartView(title: "RAM")

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        blur.frame = view.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blur)
        view.backgroundColor = UIColor.black.withAlphaComponent(0.35)

        titleLabel.text = String(localized: "Dashboard")
        titleLabel.font = .systemFont(ofSize: 57, weight: .bold)
        titleLabel.textColor = .white
        sectionLabel.text = String(localized: "dashboard.nowPlaying", defaultValue: "Now Playing")
        sectionLabel.font = .systemFont(ofSize: 31, weight: .semibold)
        sectionLabel.textColor = .white
        loadLabel.text = String(localized: "dashboard.serverLoad", defaultValue: "Server Load")
        loadLabel.font = sectionLabel.font
        loadLabel.textColor = .white
        statusLabel.font = .systemFont(ofSize: 23, weight: .regular)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        emptyLabel.text = String(localized: "Nothing is playing right now.")
        emptyLabel.font = .systemFont(ofSize: 31, weight: .medium)
        emptyLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        emptyLabel.isHidden = true

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: Self.layout())
        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        collectionView.register(PlaybackCardCell.self, forCellWithReuseIdentifier: PlaybackCardCell.reuseID)
        collectionView.delegate = self
        // Hold Select for the card's menu, as on Home's tiles.
        collectionView.addGestureRecognizer(TileLongPress.makeRecognizer(target: self, action: #selector(handleLongPress(_:))))
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] view, indexPath, id in
            let cell = view.dequeueReusableCell(withReuseIdentifier: PlaybackCardCell.reuseID, for: indexPath) as! PlaybackCardCell
            if let self, let play = plays[id] { cell.configure(play, namesServer: namesServers) }
            return cell
        }

        let charts = UIStackView(arrangedSubviews: [bandwidthChart, cpuChart, ramChart])
        charts.spacing = MediaRowMetrics.tileGap
        charts.alignment = .fill
        for chart in [bandwidthChart, cpuChart, ramChart] {
            chart.widthAnchor.constraint(equalToConstant: MediaRowMetrics.gridWidth(columns: 3)).isActive = true
        }

        for sub in [titleLabel, sectionLabel, statusLabel, collectionView!, emptyLabel, loadLabel, charts] as [UIView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 80),
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 60),
            sectionLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            sectionLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 40),
            statusLabel.leadingAnchor.constraint(equalTo: sectionLabel.trailingAnchor, constant: 24),
            statusLabel.firstBaselineAnchor.constraint(equalTo: sectionLabel.firstBaselineAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: sectionLabel.bottomAnchor, constant: 10),
            collectionView.heightAnchor.constraint(equalToConstant: PlaybackCardCell.height + 60),
            emptyLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor, constant: -20),
            charts.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: MediaRowMetrics.rowLeading),
            loadLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            loadLabel.topAnchor.constraint(equalTo: collectionView.bottomAnchor, constant: 0),
            charts.topAnchor.constraint(equalTo: loadLabel.bottomAnchor, constant: 30),
            charts.heightAnchor.constraint(equalToConstant: 360)
        ])

        let menu = UITapGestureRecognizer(target: self, action: #selector(close))
        menu.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menu)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // One update per refresh: `loaded` is published last.
        updates = model.$loaded.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.render() }
        model.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.stop()
        updates = nil
    }

    @objc private func close() { dismiss(animated: true) }

    // MARK: - Stop

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        openMenu(at: indexPath)
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let indexPath = TileLongPress.focusedCell(in: collectionView) else { return }
        openMenu(at: indexPath)
    }

    /// Home's tile menu, with Stop Playback.
    private func openMenu(at indexPath: IndexPath) {
        guard presentedViewController == nil, let id = dataSource.itemIdentifier(for: indexPath), let play = plays[id],
              play.sessionID != nil, let cell = collectionView.cellForItem(at: indexPath) else { return }
        let stop = TileMenuAction(title: "Stop Playback", systemImage: "stop.circle", destructive: true) { [weak self] in
            self?.stop(play)
        }
        present(TileMenuPopupViewController(sections: [[stop]], sourceFrame: cell.convert(cell.bounds, to: nil)),
                animated: false)
    }

    private func stop(_ play: ActivePlayback) {
        Task { [weak self] in
            do {
                try await self?.model.stop(play)
                self?.render()
            } catch {
                self?.present(ConfirmationPopupViewController(
                    title: String(localized: "Couldn’t Stop Playback"),
                    message: String(localized: "The server did not end it. Plex can only stop playback on a server with Plex Pass."),
                    confirmTitle: String(localized: "OK"), cancelTitle: nil, onConfirm: {}), animated: true)
            }
        }
    }

    private func render() {
        let list = model.plays
        plays = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        namesServers = model.namesServers
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(list.map(\.id))
        snapshot.reconfigureItems(list.map(\.id))
        dataSource.apply(snapshot, animatingDifferences: true)
        emptyLabel.isHidden = !list.isEmpty
        // Only a server that did not answer is worth a line.
        statusLabel.text = model.failed.isEmpty ? nil : String(localized: "Not reachable: \(model.failed.joined(separator: ", "))")
        renderCharts()
    }

    private func renderCharts() {
        bandwidthChart.show([.init(name: String(localized: "Total"), color: .systemBlue, values: model.bandwidth)],
                            value: model.bandwidth.last.map(ServerDashboardModel.megabits), max: nil,
                            format: ServerDashboardModel.megabits)

        // Only Plex reports its load: with no such server the panels go.
        cpuChart.isHidden = !model.reportsResources
        ramChart.isHidden = !model.reportsResources
        guard let usage = model.usage else {
            cpuChart.showUnavailable(String(localized: "No values yet."))
            ramChart.showUnavailable(String(localized: "No values yet."))
            return
        }
        let host = String(localized: "Host"), process = String(localized: "dashboard.process", defaultValue: "Server")
        cpuChart.show([.init(name: host, color: .systemPink, values: model.hostCPU),
                       .init(name: process, color: .systemGreen, values: model.processCPU)],
                      value: ServerDashboardModel.percent(usage.hostCPU), max: 100, format: ServerDashboardModel.percent)
        ramChart.show([.init(name: host, color: .systemPink, values: model.hostRAM),
                       .init(name: process, color: .systemGreen, values: model.processRAM)],
                      value: ServerDashboardModel.percent(usage.hostMemory), max: 100, format: ServerDashboardModel.percent)
    }

    private static func layout() -> UICollectionViewLayout {
        // One row of cards on the app's grid (three across, the next peeking), scrolled sideways,
        // as Plex's own dashboard lays out Now Playing.
        let width = MediaRowMetrics.gridWidth(columns: 3)
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(widthDimension: .absolute(width), heightDimension: .absolute(PlaybackCardCell.height)),
            subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = MediaRowMetrics.tileGap
        section.contentInsets = .init(top: 20, leading: MediaRowMetrics.rowLeading, bottom: 40, trailing: MediaRowMetrics.rowTrailing)
        let config = UICollectionViewCompositionalLayoutConfiguration()
        config.contentInsetsReference = .none
        return UICollectionViewCompositionalLayout(section: section, configuration: config)
    }
}

// MARK: - Card

private final class PlaybackCardCell: UICollectionViewCell {
    static let reuseID = "PlaybackCardCell"
    static let height: CGFloat = 210

    private let card = UIView()
    private let poster = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let userLabel = UILabel()
    private let deviceLabel = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let stateIcon = UIImageView()
    private let timeLabel = UILabel()
    private let methodLabel = PaddedLabel()
    private var imageTask: Task<Void, Never>?
    private var imageURL: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        card.frame = contentView.bounds
        card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(card)

        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        poster.layer.cornerRadius = 10
        poster.backgroundColor = UIColor.white.withAlphaComponent(0.06)

        func style(_ label: UILabel, _ size: CGFloat, _ weight: UIFont.Weight, _ alpha: CGFloat) {
            label.font = .systemFont(ofSize: size, weight: weight)
            label.textColor = UIColor.white.withAlphaComponent(alpha)
            label.lineBreakMode = .byTruncatingTail
        }
        style(titleLabel, 27, .semibold, 1)
        style(subtitleLabel, 21, .regular, 0.75)
        style(userLabel, 19, .medium, 0.85)
        style(deviceLabel, 19, .regular, 0.55)
        style(timeLabel, 19, .medium, 0.85)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 19, weight: .medium)
        methodLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        methodLabel.textColor = .white
        methodLabel.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        methodLabel.layer.cornerRadius = 8
        methodLabel.clipsToBounds = true
        methodLabel.setContentHuggingPriority(.required, for: .horizontal)
        methodLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        stateIcon.tintColor = UIColor.white.withAlphaComponent(0.85)
        stateIcon.contentMode = .scaleAspectFit
        stateIcon.preferredSymbolConfiguration = .init(pointSize: 16, weight: .bold)
        progress.trackTintColor = UIColor.white.withAlphaComponent(0.2)
        progress.progressTintColor = .white

        let footer = UIStackView(arrangedSubviews: [stateIcon, timeLabel, UIView(), methodLabel])
        footer.spacing = 8
        footer.alignment = .center
        let text = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel, userLabel, deviceLabel, UIView(), progress, footer])
        text.axis = .vertical
        text.spacing = 3
        text.setCustomSpacing(10, after: progress)

        for sub in [poster, text] as [UIView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            poster.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            poster.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            poster.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            poster.widthAnchor.constraint(equalTo: poster.heightAnchor, multiplier: 2.0 / 3.0),
            text.leadingAnchor.constraint(equalTo: poster.trailingAnchor, constant: 18),
            text.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            text.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            text.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            progress.heightAnchor.constraint(equalToConstant: 5),
            stateIcon.widthAnchor.constraint(equalToConstant: 18)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageURL = nil
        poster.image = nil
    }

    func configure(_ play: ActivePlayback, namesServer: Bool) {
        titleLabel.text = play.heading
        subtitleLabel.text = play.detail ?? " "
        userLabel.text = play.who(namesServer: namesServer)
        deviceLabel.text = play.device
        stateIcon.image = UIImage(systemName: play.isPaused ? "pause.fill" : "play.fill")
        timeLabel.text = play.timeText
        methodLabel.text = play.methodName
        methodLabel.isHidden = play.methodName == nil
        progress.alpha = play.progress == nil ? 0 : 1
        progress.progress = Float(play.progress ?? 0)

        let url = play.posterURL
        guard url != imageURL else { return }
        imageURL = url
        imageTask?.cancel()
        poster.image = nil
        guard let url else { return }
        imageTask = Task { [weak self] in
            let image = await ImageCacheManager.shared.image(for: url)
            guard !Task.isCancelled, self?.imageURL == url else { return }
            self?.poster.image = image
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isFocused
        coordinator.addCoordinatedAnimations {
            self.card.backgroundColor = UIColor.white.withAlphaComponent(focused ? 0.18 : 0.08)
            self.card.layer.borderColor = UIColor.white.withAlphaComponent(focused ? 0.25 : 0.08).cgColor
            self.transform = focused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
    }
}

/// A label with room around its text, for the play method badge.
private final class PaddedLabel: UILabel {
    private let inset = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: inset)) }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + inset.left + inset.right, height: size.height + inset.top + inset.bottom)
    }
}
