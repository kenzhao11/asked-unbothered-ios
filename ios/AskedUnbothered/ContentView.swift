import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showSettings = false
    @State private var exportURL: URL? = nil

    var body: some View {
        VStack(spacing: 8) {
            // Header / telemetry
            VStack(spacing: 4) {
                Text(model.statusText).font(.headline)
                HStack(spacing: 14) {
                    Label("\(model.batteryPercent)%", systemImage: "battery.75")
                    Label(model.thermalText, systemImage: "thermometer")
                    Label(timeString(model.elapsedSec), systemImage: "clock")
                    Label("点击 \(model.clicksCount)", systemImage: "hand.tap")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                if model.thermalText == "serious" || model.thermalText == "critical" {
                    Text("发热告警：\(model.thermalText)").foregroundColor(.red).font(.caption)
                }
            }
            .padding(.top, 6)

            // Controls
            HStack(spacing: 10) {
                if !model.hasVoiceprint {
                    Button(action: { model.startEnroll() }) {
                        Text(model.enrolling ? "登记中 \(Int(model.enrollProgress * 100))%" : "登记声纹(10s)")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.enrolling)
                }
                if model.running {
                    Button("停止") { model.stopSession() }.buttonStyle(.bordered)
                } else {
                    Button("开始 60 分钟测试") { model.startSession() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.hasVoiceprint || model.enrolling)
                }
                Button("设置") { showSettings = true }.buttonStyle(.bordered)
                Button("导出") { exportURL = model.telemetryURL() }.buttonStyle(.bordered)
            }

            // Transcript
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(model.transcript.suffix(40)) { u in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(u.speaker == "me" ? "我" : "别人")
                                        .font(.caption2)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(u.speaker == "me" ? Color.orange.opacity(0.25) : Color.blue.opacity(0.2))
                                        .cornerRadius(4)
                                    Text(String(format: "%.1f-%.1fs", u.start, u.end)).font(.caption2).foregroundColor(.secondary)
                                    if u.isQuestion { Text("问句").font(.caption2).foregroundColor(.purple) }
                                }
                                Text(u.text).font(.subheadline)
                                if !u.zh.isEmpty { Text(u.zh).font(.caption).foregroundColor(.secondary) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(u.id)
                        }
                        if !model.partialText.isEmpty {
                            Text("… " + model.partialText).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(maxHeight: 220)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(8)
            }

            // Tap button
            Button(action: { model.manualClick() }) {
                Text("被问到了！点一下")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)

            // Candidates
            if !model.candidates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("候选问题（左滑/点选切换）").font(.caption).foregroundColor(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(model.candidates.enumerated()), id: \.element.id) { idx, c in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("候选\(idx + 1)").font(.caption2).foregroundColor(.secondary)
                                    Text(c.text).font(.footnote).lineLimit(2)
                                    Text(c.zh.isEmpty ? "翻译中…" : c.zh).font(.caption).foregroundColor(.secondary).lineLimit(2)
                                }
                                .padding(8)
                                .frame(width: 240, alignment: .leading)
                                .background(idx == model.selectedCandidate ? Color.indigo.opacity(0.18) : Color(.secondarySystemBackground))
                                .cornerRadius(8)
                                .onTapGesture { model.selectCandidate(idx) }
                            }
                        }
                    }
                    .frame(height: 92)
                }
            }

            // Answers
            VStack(alignment: .leading, spacing: 4) {
                Text("可以直接说出口的回答").font(.caption).foregroundColor(.secondary)
                if model.answers.isEmpty && model.answerRaw.isEmpty {
                    Text("点击后这里会流式出现 2 句英文回答 + 中文意思").font(.caption2).foregroundColor(.secondary)
                }
                ForEach(Array(model.answers.enumerated()), id: \.element.id) { idx, a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(idx + 1). \(a.en)").font(.subheadline.bold())
                        if !a.zh.isEmpty { Text(a.zh).font(.caption).foregroundColor(.secondary) }
                    }
                }
                if !model.answerRaw.isEmpty && model.answers.isEmpty {
                    Text(model.answerRaw).font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)

            // Log
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(model.logLines.suffix(12), id: \.self) { l in
                        Text(l).font(.caption2).foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 60)
        }
        .padding(.horizontal, 12)
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(model)
        }
        .sheet(item: Binding(get: { exportURL.map { URLBox(url: $0) } }, set: { exportURL = $0?.url })) { box in
            ShareSheet(url: box.url)
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    private func timeString(_ t: Double) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("在线大模型（WorkBuddy Hy4.1 Flash）")) {
                    TextField("API URL", text: $model.apiURL)
                    SecureField("Access Token", text: $model.apiToken)
                    TextField("X-User-Id (uid)", text: $model.apiUserId)
                    TextField("X-Domain", text: $model.apiDomain)
                    TextField("Model", text: $model.modelName)
                    TextField("reasoning_effort", text: $model.reasoningEffort)
                }
                Section {
                    Toggle("每 5 分钟自动点击", isOn: $model.autoClickEnabled)
                }
                Section(footer: Text("Token 只保存在本机 UserDefaults，不会写进代码仓库。")) {
                    EmptyView()
                }
            }
            .navigationTitle("设置")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { dismiss() } } }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var url: URL?
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url as Any], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct URLBox: Identifiable {
    let id = UUID()
    let url: URL
}
