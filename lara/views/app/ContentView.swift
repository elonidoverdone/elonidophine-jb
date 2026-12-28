//
//  ContentView.swift
//  lara
//
//  Dopamine-style UI fork by elonidoverdone
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var mgr: laramgr
    @ObservedObject private var logger = globallogger
    @AppStorage("selectedMethod") private var selectedmethod: method = .hybrid
    @AppStorage("logsdisplaymode") private var selectedlogsdisplaymode: logsdisplaymode = .toolbar
    @AppStorage("loggerNoBS") private var loggernobs: Bool = true

    @State private var showSettings = false
    @State private var showLogs = false
    @State private var dlingkcache = false
    @State private var fetchingProfile = false
    @State private var bootstrapInstalling = false
    @State private var bootstrapDone = false
    @State private var bootstrapError: String?
    @State private var animateGlow = false
    @State private var jailbreakPhase: JailbreakPhase = .idle

    enum JailbreakPhase: String {
        case idle, exploit, offsets, vfs, sandbox, bootstrap, done, failed
        var label: String {
            switch self {
            case .idle: return "Ready"
            case .exploit: return "Exploiting Kernel..."
            case .offsets: return "Fetching Offsets..."
            case .vfs: return "Initializing VFS..."
            case .sandbox: return "Escaping Sandbox..."
            case .bootstrap: return "Installing Bootstrap..."
            case .done: return "Jailbroken!"
            case .failed: return "Failed"
            }
        }
    }

    init() {
        globallogger.capture()
    }

    var body: some View {
        ZStack {
            // Background gradient
            LinearGradient(
                colors: [Color(hex: "0a0a1a"), Color(hex: "1a0a2e"), Color(hex: "0a0a1a")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top bar
                HStack {
                    Text("elonidophine")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Spacer()
                    Button(action: { showLogs.toggle() }) {
                        Image(systemName: "terminal")
                            .font(.title3)
                            .foregroundColor(.white.opacity(0.7))
                    }
                    Button(action: { showSettings.toggle() }) {
                        Image(systemName: "gear")
                            .font(.title3)
                            .foregroundColor(.white.opacity(0.7))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)

                Spacer()

                // Status ring
                ZStack {
                    // Outer glow
                    Circle()
                        .stroke(statusColor.opacity(animateGlow ? 0.4 : 0.15), lineWidth: 3)
                        .frame(width: 220, height: 220)
                        .blur(radius: 12)

                    // Progress ring
                    Circle()
                        .stroke(Color.white.opacity(0.1), lineWidth: 6)
                        .frame(width: 200, height: 200)

                    Circle()
                        .trim(from: 0, to: progressValue)
                        .stroke(
                            statusColor,
                            style: StrokeStyle(lineWidth: 6, lineCap: .round)
                        )
                        .frame(width: 200, height: 200)
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.5), value: progressValue)

                    // Center content
                    VStack(spacing: 8) {
                        if isRunning {
                            Text("\(Int(mgr.dsprogress * 100))%")
                                .font(.system(size: 48, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                        } else if jailbreakPhase == .done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 48, weight: .bold))
                                .foregroundColor(.green)
                        } else if jailbreakPhase == .failed {
                            Image(systemName: "xmark")
                                .font(.system(size: 48, weight: .bold))
                                .foregroundColor(.red)
                        } else {
                            Image(systemName: "lock.open")
                                .font(.system(size: 48, weight: .light))
                                .foregroundColor(.white.opacity(0.6))
                        }

                        Text(jailbreakPhase.label)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))

                        if !mgr.dsstatus.isEmpty && isRunning {
                            Text(mgr.dsstatus)
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.4))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 160)
                        }
                    }
                }
                .onAppear { withAnimation(.easeInOut(duration: 2).repeatForever()) { animateGlow = true } }

                Spacer()

                // Device info
                VStack(spacing: 4) {
                    Text("\(deviceModel()) · iOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.4))
                    if mgr.dsready {
                        Text(String(format: "slide: 0x%llx", mgr.kernslide))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.white.opacity(0.3))
                    }
                }
                .padding(.bottom, 16)

                // Main action button
                Button(action: startJailbreak) {
                    HStack {
                        if isRunning {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.8)
                        }
                        Text(buttonLabel)
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(buttonEnabled ? statusColor : Color.white.opacity(0.1))
                    )
                    .foregroundColor(buttonEnabled ? .white : .white.opacity(0.3))
                }
                .disabled(!buttonEnabled)
                .padding(.horizontal, 32)

                // Profile status
                if !mgr.profileReady && !isRunning && jailbreakPhase != .done {
                    VStack(spacing: 8) {
                        Text("No signed profile for this device")
                            .font(.system(size: 13))
                            .foregroundColor(.orange)
                        Button(action: { fetchSignedProfile() }) {
                            if fetchingProfile {
                                HStack { Text("Fetching..."); ProgressView().tint(.white) }
                            } else {
                                Text("Fetch Profile")
                            }
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.cyan)
                        .disabled(fetchingProfile)
                    }
                    .padding(.top, 12)
                }

                // Bootstrap status after jailbreak
                if jailbreakPhase == .done && !bootstrapDone {
                    Button(action: installBootstrap) {
                        HStack {
                            if bootstrapInstalling {
                                ProgressView().tint(.white).scaleEffect(0.8)
                            }
                            Text(bootstrapInstalling ? "Installing Sileo..." : "Install Sileo")
                                .font(.system(size: 15, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.purple.opacity(0.8)))
                        .foregroundColor(.white)
                    }
                    .disabled(bootstrapInstalling)
                    .padding(.horizontal, 32)
                    .padding(.top, 12)
                }

                if bootstrapDone {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text("Sileo installed — respring to activate")
                            .font(.system(size: 14))
                            .foregroundColor(.green)
                    }
                    .padding(.top, 12)

                    Button("Respring") {
                        mgr.respring()
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.cyan)
                    .padding(.top, 8)
                }

                if let err = bootstrapError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundColor(.red)
                        .padding(.top, 8)
                }

                Spacer().frame(height: 32)
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showLogs) { LogsSheet() }
        .onAppear {
            if !mgr.profileReady && !fetchingProfile {
                fetchSignedProfile()
            }
        }
    }

    // MARK: - Computed

    private var isRunning: Bool {
        mgr.dsrunning || mgr.vfsrunning || mgr.sbxrunning || bootstrapInstalling
    }

    private var statusColor: Color {
        switch jailbreakPhase {
        case .idle: return .cyan
        case .exploit, .offsets, .vfs, .sandbox, .bootstrap: return .purple
        case .done: return .green
        case .failed: return .red
        }
    }

    private var progressValue: Double {
        switch jailbreakPhase {
        case .idle: return 0
        case .exploit: return mgr.dsprogress * 0.5
        case .offsets: return 0.55
        case .vfs: return 0.7
        case .sandbox: return 0.85
        case .bootstrap: return 0.95
        case .done: return 1.0
        case .failed: return mgr.dsprogress * 0.5
        }
    }

    private var buttonLabel: String {
        if isRunning { return jailbreakPhase.label }
        if jailbreakPhase == .done { return "Jailbroken" }
        if jailbreakPhase == .failed { return "Retry Jailbreak" }
        return "Jailbreak"
    }

    private var buttonEnabled: Bool {
        if isRunning { return false }
        if jailbreakPhase == .done { return false }
        if !mgr.profileReady { return false }
        if isdebugged() { return false }
        return true
    }

    // MARK: - Actions

    private func startJailbreak() {
        jailbreakPhase = .exploit

        offsets_init()
        mgr.profileReady = lara_profile_ready()

        mgr.run { success in
            guard success else {
                jailbreakPhase = .failed
                return
            }

            // Fetch offsets if needed
            if !mgr.hasOffsets {
                jailbreakPhase = .offsets
                DispatchQueue.global(qos: .userInitiated).async {
                    let fetched = fetchkcache()
                    if fetched { let _ = dlkcache() }
                    DispatchQueue.main.async {
                        mgr.hasOffsets = true
                    }
                }
            }

            // VFS + SBX
            jailbreakPhase = .vfs
            mgr.vfsinit { vfsOK in
                guard vfsOK else {
                    jailbreakPhase = .failed
                    return
                }
                jailbreakPhase = .sandbox
                mgr.sbxescape { sbxOK in
                    if sbxOK {
                        jailbreakPhase = .done
                    } else {
                        jailbreakPhase = .failed
                    }
                }
            }
        }
    }

    private func installBootstrap() {
        guard !bootstrapInstalling else { return }
        bootstrapInstalling = true
        bootstrapError = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let result = BootstrapInstaller.install(mgr: mgr)
            DispatchQueue.main.async {
                bootstrapInstalling = false
                if result.success {
                    bootstrapDone = true
                } else {
                    bootstrapError = result.error
                }
            }
        }
    }

    private func fetchSignedProfile() {
        guard !fetchingProfile else { return }
        fetchingProfile = true
        RemoteProfileUpdater.shared.refreshProfile { ok, status in
            DispatchQueue.main.async {
                offsets_init()
                mgr.profileReady = lara_profile_ready()
                fetchingProfile = false
            }
        }
    }

    private func deviceModel() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(validatingUTF8: $0) ?? "Unknown"
            }
        }
    }
}

// MARK: - Logs Sheet

struct LogsSheet: View {
    @ObservedObject private var logger = globallogger
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(logger.logs.joined(separator: "\n"))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.green)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.black)
            .navigationTitle("Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy All") {
                        UIPasteboard.general.string = logger.logs.joined(separator: "\n")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Color Hex Extension

extension Color {
    init(hex: String) {
        let scanner = Scanner(string: hex)
        var rgb: UInt64 = 0
        scanner.scanHexInt64(&rgb)
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}

#Preview {
    ContentView()
        .environmentObject(laramgr())
}
