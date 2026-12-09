// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  ServerDashboardView.swift
//  Rivulet
//
//  The server dashboard for iPhone, iPad and Mac (#798): the plays in progress as cards in one
//  sideways row, a context menu to stop one, and the server's load below. tvOS draws its own
//  (`ServerDashboardViewController`) from the same model. Each app passes its image view.
//

import Charts
import SwiftUI

struct ServerDashboardView<Art: View>: View {
    @StateObject private var model: ServerDashboardModel
    /// The app's remote image view, filling the frame it is given.
    @ViewBuilder let art: (URL) -> Art
    @State private var stopFailed = false

    init(providers: @escaping @MainActor () -> [any MediaProvider], @ViewBuilder art: @escaping (URL) -> Art) {
        _model = StateObject(wrappedValue: ServerDashboardModel(providers: providers))
        self.art = art
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(String(localized: "dashboard.nowPlaying", defaultValue: "Now Playing"))
                if !model.failed.isEmpty {
                    Text("Not reachable: \(model.failed.joined(separator: ", "))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if model.plays.isEmpty {
                    Text(model.loaded ? String(localized: "Nothing is playing right now.") : " ")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 16) {
                            ForEach(model.plays) { play in
                                // Long press or right click, as on the library's tiles.
                                card(play).contextMenu {
                                    if play.sessionID != nil {
                                        Button(String(localized: "Stop Playback"), systemImage: "stop.circle", role: .destructive) {
                                            Task { do { try await model.stop(play) } catch { stopFailed = true } }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                header(String(localized: "dashboard.serverLoad", defaultValue: "Server Load"))
                    .padding(.top, 12)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                    chart(String(localized: "Bandwidth"),
                          value: model.bandwidth.last.map(ServerDashboardModel.megabits),
                          series: [(String(localized: "Total"), .blue, model.bandwidth)],
                          top: max((model.bandwidth.max() ?? 0) * 1.15, 1),
                          format: ServerDashboardModel.megabits)
                    // Only Plex reports its load.
                    if model.reportsResources {
                        resourceChart("CPU", host: model.hostCPU, process: model.processCPU, now: model.usage?.hostCPU)
                        resourceChart("RAM", host: model.hostRAM, process: model.processRAM, now: model.usage?.hostMemory)
                    }
                }
            }
            .padding()
        }
        .navigationTitle(String(localized: "Dashboard"))
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .alert(String(localized: "Couldn’t Stop Playback"), isPresented: $stopFailed) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text("The server did not end it. Plex can only stop playback on a server with Plex Pass.")
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.title3.weight(.semibold))
    }

    // MARK: - Card

    private func card(_ play: ActivePlayback) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let url = play.posterURL { art(url) } else { Color.secondary.opacity(0.15) }
            }
            .frame(width: 72, height: 108)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(play.heading).font(.headline).lineLimit(1)
                if let detail = play.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                Text(play.who(namesServer: model.namesServers)).font(.footnote.weight(.medium)).lineLimit(1)
                if let device = play.device { Text(device).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 6)
                if let progress = play.progress { ProgressView(value: progress).tint(.primary) }
                HStack(spacing: 6) {
                    Image(systemName: play.isPaused ? "pause.fill" : "play.fill").font(.caption)
                    Text(play.timeText).font(.caption.monospacedDigit())
                    Spacer(minLength: 8)
                    if let method = play.methodName {
                        Text(method).font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 330, height: 132, alignment: .topLeading)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Charts

    private func resourceChart(_ title: String, host: [Double], process: [Double], now: Double?) -> some View {
        chart(title, value: now.map(ServerDashboardModel.percent),
              series: [(String(localized: "Host"), .pink, host),
                       (String(localized: "dashboard.process", defaultValue: "Server"), .green, process)],
              top: 100, format: ServerDashboardModel.percent)
    }

    /// Two minutes of samples, newest at the right edge; x is the sample's offset from now.
    private func chart(_ title: String, value: String?, series: [(name: String, color: Color, values: [Double])],
                       top: Double, format: @escaping (Double) -> String) -> some View {
        let capacity = ServerDashboardModel.capacity
        let ticks: [(Int, String)] = [(-18, "1m 30s"), (-12, "1m"), (-6, "30s"),
                                      (0, String(localized: "dashboard.now", defaultValue: "now"))]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let value { Text(value).font(.headline.monospacedDigit()) }
            }
            Chart {
                ForEach(series, id: \.name) { line in
                    ForEach(Array(line.values.enumerated()), id: \.offset) { index, sample in
                        LineMark(x: .value("Time", index - (line.values.count - 1)),
                                 y: .value(line.name, sample))
                        .foregroundStyle(by: .value("Series", line.name))
                    }
                }
            }
            .chartForegroundStyleScale(domain: series.map(\.name), range: series.map(\.color))
            .chartLegend(series.count > 1 ? .visible : .hidden)
            .chartXScale(domain: -(capacity - 1)...0)
            .chartYScale(domain: 0...top)
            .chartXAxis {
                AxisMarks(values: ticks.map(\.0)) { mark in
                    AxisValueLabel {
                        if let tick = mark.as(Int.self), let label = ticks.first(where: { $0.0 == tick })?.1 { Text(label) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, top / 2, top]) { mark in
                    AxisGridLine()
                    AxisValueLabel { if let number = mark.as(Double.self) { Text(format(number)) } }
                }
            }
            .frame(height: 160)
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
