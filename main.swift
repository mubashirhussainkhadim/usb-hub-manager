// USB Hub Manager: menu bar app for the streaming USB hub (capture card, camera, headphone, wire).
// Shows what is plugged where, power used vs the hub's budget, warns about the headphone sharing
// a USB 2.0 hub with video devices, keeps sound on the headphone, and alerts when a device drops.
// Build: ./build.sh   |   Text report: "USB Hub Manager.app/Contents/MacOS/USBHubManager" --dump
import AppKit
import SwiftUI
import IOKit
import IOKit.usb
import CoreAudio
import ServiceManagement
import UserNotifications

// MARK: - USB

enum Role: String, CaseIterable {
    case capture = "Capture card", camera = "Camera", headphone = "Headphone", lan = "Wire (LAN)", hub = "Hub", other = "Other"
}

struct USBDev {
    var id: UInt64 = 0
    var name = ""
    var vid = 0, pid = 0
    var speed = 0            // bits per second
    var mA = -1              // -1 = unknown
    var isHub = false
    var parentHub: UInt64?   // registry id of the external hub this is plugged into
    var hubSupply: Int?      // hubs only: mA the Mac gives this hub
    var classes = Set<Int>()
    var bsd: String?
    var role = Role.other
    var key: String { String(format: "%04x:%04x", vid, pid) }
}

func prop<T>(_ e: io_registry_entry_t, _ k: String) -> T? {
    IORegistryEntryCreateCFProperty(e, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? T
}
func regID(_ e: io_registry_entry_t) -> UInt64 { var i: UInt64 = 0; IORegistryEntryGetRegistryEntryID(e, &i); return i }

var powerCache = [String: Int]()

func autoRole(_ d: USBDev) -> Role {
    let n = d.name.lowercased()
    if d.isHub { return .hub }
    if d.classes.contains(14) {
        if d.vid == 0x046d || n.contains("cam") { return .camera }
        if n.contains("usb video") || n.contains("capture") || n.contains("hdmi") || n.contains("game") { return .capture }
        return .camera
    }
    if n.contains("eksa") || n.contains("headset") || n.contains("headphone") { return .headphone }
    if d.classes.contains(1) { return .headphone }
    if d.classes.contains(2) || d.classes.contains(10) || n.contains("lan") || n.contains("ethernet") { return .lan }
    return .other
}

func scanUSB() -> [USBDev] {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(it) }
    var out = [USBDev]()
    while true {
        let s = IOIteratorNext(it)
        if s == 0 { break }
        defer { IOObjectRelease(s) }
        var d = USBDev()
        d.id = regID(s)
        d.vid = prop(s, "idVendor") ?? 0
        d.pid = prop(s, "idProduct") ?? 0
        let nm: String? = prop(s, "kUSBProductString") ?? prop(s, "USB Product Name")
        let vendor: String? = prop(s, "USB Vendor Name")
        d.name = (nm?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? (vendor.map { "\($0) device" } ?? "USB device")
        d.speed = prop(s, "UsbLinkSpeed") ?? 0
        d.isHub = ((prop(s, "bDeviceClass") as Int?) ?? 0) == 9
        // parent hub (walk up the IOService plane)
        var cur = s; IOObjectRetain(cur)
        while true {
            var parent: io_registry_entry_t = 0
            let ok = IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) == KERN_SUCCESS
            IOObjectRelease(cur)
            if !ok || parent == 0 { break }
            if IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 { d.parentHub = regID(parent); IOObjectRelease(parent); break }
            cur = parent
        }
        if d.isHub {
            var cit: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(s, kIOServicePlane, &cit) == KERN_SUCCESS {
                while true { let c = IOIteratorNext(cit); if c == 0 { break }
                    if let v: Int = prop(c, "kUSBHubPowerSupply") { d.hubSupply = v }
                    IOObjectRelease(c) }
                IOObjectRelease(cit)
            }
        } else {
            var cit: io_iterator_t = 0
            if IORegistryEntryCreateIterator(s, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &cit) == KERN_SUCCESS {
                while true { let c = IOIteratorNext(cit); if c == 0 { break }
                    if IOObjectConformsTo(c, "IOUSBHostInterface") != 0, let cl: Int = prop(c, "bInterfaceClass") { d.classes.insert(cl) }
                    IOObjectRelease(c) }
                IOObjectRelease(cit)
            }
            d.bsd = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "BSD Name" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively)) as? String
        }
        if d.name == "USB device", d.classes.contains(8) { d.name = "Card reader (hub ka)" }
        if let a: Int = prop(s, "UsbPowerSinkAllocation") { d.mA = a }
        else {
            let cfg: Int = prop(s, "kUSBCurrentConfiguration") ?? 1
            let ck = "\(d.key)/\(cfg)"
            if let c = powerCache[ck] { d.mA = c } else { d.mA = Int(usb_max_power_mA(s, Int32(cfg))); powerCache[ck] = d.mA }
        }
        if let saved = UserDefaults.standard.string(forKey: "role.\(d.key)"), let r = Role(rawValue: saved), !d.isHub { d.role = r } else { d.role = autoRole(d) }
        out.append(d)
    }
    return out.sorted { $0.id < $1.id }
}

// MARK: - Audio

struct ADev { var id: AudioDeviceID; var name: String; var builtIn: Bool; var usb: Bool; var hasOut: Bool; var hasIn: Bool }

func aAddr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func audioDevices() -> [ADev] {
    var addr = aAddr(kAudioHardwarePropertyDevices); var size: UInt32 = 0
    let sys = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.map { id in
        var na = aAddr(kAudioObjectPropertyName); var cf: Unmanaged<CFString>?; var ns = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(id, &na, 0, nil, &ns, &cf)
        let name = (cf?.takeRetainedValue() as String?) ?? "?"
        var ta = aAddr(kAudioDevicePropertyTransportType); var t: UInt32 = 0; var ts = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &ta, 0, nil, &ts, &t)
        func streams(_ scope: AudioObjectPropertyScope) -> Bool { var a = aAddr(kAudioDevicePropertyStreams, scope); var s: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &s) == noErr && s > 0 }
        return ADev(id: id, name: name, builtIn: t == kAudioDeviceTransportTypeBuiltIn, usb: t == kAudioDeviceTransportTypeUSB,
                    hasOut: streams(kAudioObjectPropertyScopeOutput), hasIn: streams(kAudioObjectPropertyScopeInput))
    }
}
func defaultAudio(_ sel: AudioObjectPropertySelector) -> AudioDeviceID {
    var a = aAddr(sel); var id: AudioDeviceID = 0; var s = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &s, &id); return id
}
@discardableResult func setDefaultAudio(_ sel: AudioObjectPropertySelector, _ id: AudioDeviceID) -> Bool {
    var a = aAddr(sel); var v = id
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &v) == noErr
}

// MARK: - Network

func ipv4(_ ifn: String) -> String? {
    var p: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&p) == 0 else { return nil }
    defer { freeifaddrs(p) }
    var c = p; var ip: String?
    while let a = c {
        if String(cString: a.pointee.ifa_name) == ifn, let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { ip = String(cString: host) }
        }
        c = a.pointee.ifa_next
    }
    return ip
}

// MARK: - Game Sound Monitor (remote control)

let gsmID = "com.mubashir.gamesoundmonitor"
struct GSM { var installed = false; var remote = false; var running = false; var state = "stopped"; var volume = 100; var text = "" }
func gsmState() -> GSM {
    var g = GSM()
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: gsmID)
    g.installed = url != nil
    // start / stop / volume from here needs Game Sound Monitor 2.2 or newer; older ones can only be opened and closed
    if let v = url.flatMap({ Bundle(url: $0) })?.infoDictionary?["CFBundleShortVersionString"] as? String { g.remote = v.compare("2.2", options: .numeric) != .orderedAscending }
    g.running = !NSRunningApplication.runningApplications(withBundleIdentifier: gsmID).isEmpty
    CFPreferencesAppSynchronize(gsmID as CFString)
    if g.running, !g.remote { g.state = "playing" }
    if g.running, g.remote, let raw = CFPreferencesCopyAppValue("remoteState" as CFString, gsmID as CFString) as? String {
        let p = raw.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        if p.count == 3 { g.state = p[0]; g.volume = Int(p[1]) ?? 100; g.text = p[2] }
    } else if let v = CFPreferencesCopyAppValue("volume" as CFString, gsmID as CFString) as? Double { g.volume = Int((v * 100).rounded()) }
    return g
}
func gsmSend(_ cmd: String) {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("\(gsmID).cmd"), object: cmd, userInfo: nil, deliverImmediately: true)
}
func gsmLaunch() {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: gsmID) else { return }
    let c = NSWorkspace.OpenConfiguration(); c.activates = false
    NSWorkspace.shared.openApplication(at: url, configuration: c, completionHandler: nil)
}

// MARK: - Status

struct Status {
    var devs = [USBDev]()
    var audio = [ADev]()
    var outID: AudioDeviceID = 0, inID: AudioDeviceID = 0
    var gsm = GSM()
    var warnings = [String]()
    var notes = [String]()
    var level = 0   // 0 ok, 1 warning, 2 problem

    func root(of d: USBDev) -> USBDev? {
        var cur = d; var top: USBDev?
        while let p = cur.parentHub, let h = devs.first(where: { $0.id == p }) { top = h; cur = h }
        return top
    }
    var rootHubs: [USBDev] { devs.filter { $0.isHub && $0.parentHub == nil } }
    func members(of hub: USBDev) -> [USBDev] { devs.filter { !$0.isHub && root(of: $0)?.id == hub.id } }
    func used(_ hub: USBDev) -> Int { devs.filter { $0.id != hub.id && root(of: $0)?.id == hub.id }.reduce(0) { $0 + max($1.mA, 0) } }
    func first(_ r: Role) -> USBDev? { devs.first { $0.role == r } }
    func audioDev(for d: USBDev) -> ADev? {
        let n = d.name.lowercased()
        return audio.first { $0.usb && ($0.name.lowercased().contains(n) || n.contains($0.name.lowercased())) }
            ?? audio.first { $0.usb && $0.name.lowercased().split(separator: " ").first.map { n.contains($0) } == true }
    }
    func name(_ id: AudioDeviceID) -> String { audio.first { $0.id == id }?.name ?? "?" }
}

func speedLabel(_ bps: Int) -> String { bps >= 5_000_000_000 ? "USB 3" : bps >= 480_000_000 ? "USB 2.0" : bps > 0 ? "USB 1.1" : "USB" }
func mAText(_ v: Int) -> String { v >= 0 ? "\(v) mA" : "? mA" }

func gather() -> Status {
    var s = Status()
    s.devs = scanUSB(); s.audio = audioDevices()
    s.gsm = gsmState()
    s.outID = defaultAudio(kAudioHardwarePropertyDefaultOutputDevice); s.inID = defaultAudio(kAudioHardwarePropertyDefaultInputDevice)
    func warn(_ t: String, _ l: Int) { s.warnings.append(t); s.level = max(s.level, l) }
    for hub in s.rootHubs {
        let used = s.used(hub)
        if let sup = hub.hubSupply, sup > 0, used > Int(Double(sup) * 0.9) { warn("Hub ki power poori ho rahi hai: \(used) / \(sup) mA", 2) }
        let m = s.members(of: hub)
        let video = m.filter { $0.role == .capture || $0.role == .camera }
        if hub.speed <= 480_000_000, !video.isEmpty, let hp = m.first(where: { $0.role == .headphone }) {
            // only a real problem when the headphone's sound is actually failing
            if s.audioDev(for: hp) == nil || (s.gsm.running && s.gsm.state == "waiting") {
                warn("Headphone ki awaz nahi chal rahi (video wale USB 2.0 hub par hai)", 2)
                warn("  Hal: headphone seedha Mac ke port mein lagayein", 2)
            } else { s.notes.append("Headphone video wale USB 2.0 hub par hai. Awaz band ho to Mac ke port mein lagayein") }
        }
    }
    for d in s.devs where d.role == .lan {
        if let b = d.bsd { let ip = ipv4(b)
            if ip == nil { warn("Wire (\(b)): cable nahi lagi ya IP nahi mila", 1) }
            else if ip!.hasPrefix("169.254") { warn("Wire (\(b)): router IP nahi de raha", 2) } }
    }
    if let hp = s.first(.headphone), let ad = s.audioDev(for: hp), ad.hasOut, s.outID != ad.id, s.audio.first(where: { $0.id == s.outID })?.builtIn == true {
        warn("Awaz Mac ke speaker par ja rahi hai, headphone par nahi", 1)
    }
    if s.gsm.installed, s.gsm.remote || !s.gsm.running, s.first(.capture) != nil, s.first(.headphone) != nil, s.gsm.state != "playing" {
        warn("Game ki awaz headphone mein nahi aa rahi (Game Sound Monitor \(s.gsm.running ? "ruka hua" : "band"))", 1)
    }
    return s
}

func gsmLine(_ g: GSM) -> String {
    if !g.installed { return "install nahi" }
    if !g.running { return "band hai" }
    if !g.remote { return "khula hai (control ke liye version 2.2+ chahiye)" }
    switch g.state { case "playing": return "chal raha hai, volume \(g.volume)%"; case "waiting": return "device ka intezar"; default: return "ruka hua" }
}

func report(_ s: Status) -> String {
    var l = [String]()
    l.append(s.warnings.isEmpty ? "OK: sab theek hai" : "MASLE: \(s.warnings.count)")
    s.warnings.forEach { l.append("  ! \($0)") }
    s.notes.forEach { l.append("  note: \($0)") }
    for r in [Role.capture, .camera, .headphone] {
        if let d = s.first(r) { l.append("\(r.rawValue): \(d.name) [\(s.root(of: d) != nil ? "hub par" : "Mac ke port par"), \(mAText(d.mA))]") } else { l.append("\(r.rawValue): laga nahi") }
    }
    for hub in s.rootHubs {
        l.append("Hub: \(hub.name) (\(speedLabel(hub.speed))) power \(s.used(hub)) / \(hub.hubSupply.map(String.init) ?? "?") mA")
        for d in s.devs where d.id != hub.id && s.root(of: d)?.id == hub.id { l.append("   - \(d.name) \(d.key) | \(mAText(d.mA)) | \(d.role.rawValue)\(d.bsd.map { " | \($0) \(ipv4($0) ?? "no IP")" } ?? "")") }
    }
    for d in s.devs where s.root(of: d) == nil && !d.isHub { l.append("Mac port: \(d.name) \(d.key) | \(mAText(d.mA)) | \(d.role.rawValue)") }
    l.append("Awaz (output): \(s.name(s.outID))   Mic (input): \(s.name(s.inID))")
    l.append("Game Sound Monitor: \(gsmLine(s.gsm))\(s.gsm.text.isEmpty ? "" : " | \(s.gsm.text)")")
    return l.joined(separator: "\n")
}

if CommandLine.arguments.contains("--dump") { print(report(gather())); exit(0) }

// MARK: - App

final class Model: ObservableObject {
    @Published var s = Status()
    @Published var autoAudio = true
    @Published var alerts = true
    @Published var login = false
    weak var app: App?
}

extension Role {
    var icon: String {
        switch self { case .capture: return "gamecontroller.fill"; case .camera: return "web.camera.fill"; case .headphone: return "headphones"
        case .lan: return "network"; case .hub: return "cable.connector"; case .other: return "externaldrive.fill" }
    }
    var color: Color {
        switch self { case .capture: return .green; case .camera: return .red; case .headphone: return .orange; case .lan: return .blue; default: return .gray }
    }
}

struct Card<Content: View>: View {
    let title: String; let icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

struct Chip: View {
    let role: Role; let dev: USBDev?; var detail: String? = nil
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: role.icon).font(.system(size: 11, weight: .semibold))
            Text(role.rawValue).font(.system(size: 11, weight: .semibold))
            if let detail { Text(detail).font(.system(size: 11)).opacity(0.8) }
            Image(systemName: dev != nil ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 11))
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .foregroundStyle(dev != nil ? Color.green : Color.red)
        .background(Capsule().fill((dev != nil ? Color.green : Color.red).opacity(0.14)))
        .help(dev?.name ?? "\(role.rawValue) laga nahi")
    }
}

struct DeviceRow: View {
    let d: USBDev; let onHub: Bool; let model: Model
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: d.role.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(d.role.color.gradient))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: d.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(verbatim: sub).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Menu {
                ForEach(Role.allCases.filter { $0 != .hub }, id: \.self) { r in
                    Button { model.app?.setRole(d.key, r) } label: { if d.role == r { Label(r.rawValue, systemImage: "checkmark") } else { Text(r.rawValue) } }
                }
            } label: { Text(d.role.rawValue).font(.system(size: 11)) }
            .menuStyle(.borderlessButton).fixedSize().help("Yeh device kya hai?")
        }
    }
    var sub: String {
        var t = mAText(d.mA)
        if let b = d.bsd { t += "  ·  \(ipv4(b) ?? "IP nahi mila")" }
        return t
    }
}

struct GSMCard: View {
    @ObservedObject var model: Model
    @State private var vol = 100.0
    @State private var dragging = false
    var body: some View {
        let g = model.s.gsm
        Card(title: "Game Sound Monitor", icon: "speaker.wave.3.fill") {
            HStack(spacing: 8) {
                Circle().fill(!g.running ? Color.gray : g.state == "playing" ? .green : g.state == "waiting" ? .orange : .gray).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Game ki awaz").font(.system(size: 13, weight: .medium))
                    Text(g.running && !g.text.isEmpty ? g.text : gsmLine(g)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { g.running && g.state != "stopped" }, set: { _ in model.app?.gsmToggle() }))
                    .toggleStyle(.switch).labelsHidden()
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                Slider(value: $vol, in: 0...100) { editing in dragging = editing; if !editing { model.app?.gsmVolume(vol) } }
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                Text("\(Int(vol))%").font(.system(size: 11, design: .monospaced)).frame(width: 36, alignment: .trailing)
            }.disabled(!g.running || !g.remote)
            HStack {
                Button("Window kholo") { model.app?.gsmShow() }
                Button("App band karo") { model.app?.gsmQuit() }.disabled(!g.running)
            }.controlSize(.small)
        }
        .onAppear { vol = Double(g.volume) }
        .onChange(of: g.volume) { _, v in if !dragging { vol = Double(v) } }
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    var body: some View {
        let s = model.s
        let problems = s.warnings.filter { !$0.hasPrefix("  ") }.count
        VStack(alignment: .leading, spacing: 12) {
            // header
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 0) {
                    Text("USB Hub Manager").font(.system(size: 16, weight: .bold))
                    Text("Stream ke devices ek nazar mein").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Label(problems == 0 ? "Sab theek hai" : "\(problems) masla", systemImage: problems == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 11).padding(.vertical, 6)
                    .foregroundStyle(.white).background(Capsule().fill(s.level == 0 ? Color.green : s.level == 1 ? .orange : .red))
            }
            HStack(spacing: 7) {
                Chip(role: .capture, dev: s.first(.capture)); Chip(role: .camera, dev: s.first(.camera)); Chip(role: .headphone, dev: s.first(.headphone))
                Chip(role: .lan, dev: s.first(.lan).flatMap { d in d.bsd.flatMap { ipv4($0) }.map { _ in d } }, detail: s.first(.lan).flatMap { $0.bsd }.flatMap { ipv4($0) })
                Spacer(minLength: 0)
            }
            if !s.warnings.isEmpty || !s.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(s.warnings.enumerated()), id: \.offset) { _, w in
                        if w.hasPrefix("  ") { Text(w.trimmingCharacters(in: .whitespaces)).font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 22) }
                        else { Label(w, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(s.level == 2 ? Color.red : .orange) }
                    }
                    ForEach(Array(s.notes.enumerated()), id: \.offset) { _, n in
                        Label(n, systemImage: "info.circle").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill((s.warnings.isEmpty ? Color.gray : s.level == 2 ? .red : .orange).opacity(0.10)))
            }
            HStack(alignment: .top, spacing: 12) {
                // left: hubs and devices
                VStack(spacing: 12) {
                    ForEach(s.rootHubs, id: \.id) { hub in
                        let used = s.used(hub); let sup = hub.hubSupply ?? 0
                        let frac = sup > 0 ? min(1, Double(used) / Double(sup)) : 0
                        Card(title: "\(hub.name)  ·  \(speedLabel(hub.speed))", icon: "cable.connector") {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack { Text("Power").font(.system(size: 12, weight: .medium)); Spacer()
                                    Text(verbatim: sup > 0 ? "\(used) / \(sup) mA" : "\(used) mA").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary) }
                                ProgressView(value: frac).tint(frac > 0.9 ? .red : frac > 0.75 ? .orange : .green)
                            }
                            let kids = s.devs.filter { !$0.isHub && s.root(of: $0)?.id == hub.id }
                            if kids.isEmpty { Text("Hub khali hai").font(.system(size: 12)).foregroundStyle(.secondary) }
                            ForEach(kids, id: \.id) { DeviceRow(d: $0, onHub: true, model: model) }
                        }
                    }
                    let direct = s.devs.filter { !$0.isHub && s.root(of: $0) == nil }
                    if !direct.isEmpty {
                        Card(title: "Mac ke port par seedha", icon: "laptopcomputer") { ForEach(direct, id: \.id) { DeviceRow(d: $0, onHub: false, model: model) } }
                    }
                    if s.rootHubs.isEmpty && direct.isEmpty {
                        Card(title: "USB", icon: "cable.connector") { Text("Koi USB device nahi laga").font(.system(size: 12)).foregroundStyle(.secondary) }
                    }
                }.frame(width: 330)
                // right: sound, game sound, settings
                VStack(spacing: 12) {
                    Card(title: "Awaz", icon: "headphones") {
                        HStack { Text("Output").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading); Text(s.name(s.outID)).font(.system(size: 13, weight: .medium)).lineLimit(1) }
                        HStack { Text("Mic").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading); Text(s.name(s.inID)).font(.system(size: 13, weight: .medium)).lineLimit(1) }
                        HStack {
                            Button("Headphone par karo") { model.app?.fixAudio() }.controlSize(.small)
                                .disabled(s.first(.headphone).flatMap { s.audioDev(for: $0) } == nil)
                            Spacer()
                            Toggle("Auto", isOn: Binding(get: { model.autoAudio }, set: { model.app?.setAuto($0) })).toggleStyle(.switch).controlSize(.small)
                                .help("Awaz Mac ke speaker par chali jaye to khud headphone par wapas kar de")
                        }
                    }
                    if s.gsm.installed { GSMCard(model: model) }
                    Card(title: "Settings", icon: "gearshape.fill") {
                        Toggle("Device nikalne par alert", isOn: Binding(get: { model.alerts }, set: { model.app?.setAlerts($0) })).toggleStyle(.switch).controlSize(.small)
                        Toggle("Login par khud chalu ho", isOn: Binding(get: { model.login }, set: { _ in model.app?.toggleLogin() })).toggleStyle(.switch).controlSize(.small)
                        HStack { Button("Report copy karo") { model.app?.copyReport() }; Spacer(); Button("Quit") { NSApp.terminate(nil) } }.controlSize(.small)
                    }.font(.system(size: 12))
                }.frame(width: 300)
            }
        }
        .padding(14).frame(width: 670).fixedSize(horizontal: false, vertical: true)
    }
}

final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true }; override var canBecomeMain: Bool { true } }

final class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    let model = Model()
    var status = Status()
    var lastRoles = [Role: String]()
    let ud = UserDefaults.standard
    var autoAudio: Bool { get { ud.object(forKey: "autoAudio") as? Bool ?? true } set { ud.set(newValue, forKey: "autoAudio") } }
    var alerts: Bool { get { ud.object(forKey: "alerts") as? Bool ?? true } set { ud.set(newValue, forKey: "alerts") } }

    func applicationDidFinishLaunching(_ n: Notification) {
        model.app = self
        if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        let host = NSHostingController(rootView: Panel(model: model))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host; popover.behavior = .transient; popover.animates = true
        item.button?.target = self; item.button?.action = #selector(togglePanel)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        tick(first: true)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick(first: false) }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 { snapshot(to: CommandLine.arguments[i + 1]) }
        if CommandLine.arguments.contains("--show") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.togglePanel() } }
    }

    /// Renders the panel to a PNG (for the README): USBHubManager --snapshot out.png [--dark]
    func snapshot(to path: String) {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let view = NSHostingView(rootView: Panel(model: model).background(Color(nsColor: .windowBackgroundColor))
            .clipShape(shape).overlay(shape.strokeBorder(Color.primary.opacity(0.15))))
        let size = view.fittingSize
        let win = KeyWindow(contentRect: NSRect(x: 80, y: 80, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isOpaque = false; win.backgroundColor = .clear; win.hasShadow = false
        win.contentView = view
        NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil)   // key window = controls drawn in colour
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
    }

    @objc func togglePanel() {
        guard let b = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        tick(first: true)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func tick(first: Bool) {
        status = gather()
        // keep sound on the headphone when macOS fell back to the built-in speaker / mic
        if autoAudio, let hp = status.first(.headphone), let ad = status.audioDev(for: hp) {
            var changed = false
            if ad.hasOut, status.outID != ad.id, status.audio.first(where: { $0.id == status.outID })?.builtIn == true { changed = setDefaultAudio(kAudioHardwarePropertyDefaultOutputDevice, ad.id) || changed }
            if ad.hasIn, status.inID != ad.id, status.audio.first(where: { $0.id == status.inID })?.builtIn == true { changed = setDefaultAudio(kAudioHardwarePropertyDefaultInputDevice, ad.id) || changed }
            if changed { notify("Awaz headphone par kar di", ad.name, sound: false); status = gather() }
        }
        // alert when a stream device drops or comes back
        var now = [Role: String]()
        for r in [Role.capture, .camera, .headphone, .lan] { if let d = status.first(r) { now[r] = d.name } }
        if !first, alerts {
            for (r, name) in lastRoles where now[r] == nil { notify("\(r.rawValue) nikal gaya!", name, sound: true) }
            for (r, name) in now where lastRoles[r] == nil { notify("\(r.rawValue) lag gaya", name, sound: false) }
        }
        lastRoles = now
        model.s = status; model.autoAudio = autoAudio; model.alerts = alerts; model.login = SMAppService.mainApp.status == .enabled
        draw()
    }

    func draw() {
        guard let b = item.button else { return }
        let sym = status.level == 0 ? "cable.connector" : "exclamationmark.triangle.fill"
        var img = NSImage(systemSymbolName: sym, accessibilityDescription: "USB Hub Manager")
        if status.level > 0 { img = img?.withSymbolConfiguration(.init(paletteColors: [status.level == 2 ? .systemRed : .systemOrange])); img?.isTemplate = false }
        else { img?.isTemplate = true }
        b.image = img
        b.title = status.level == 0 ? "" : " \(status.warnings.filter { !$0.hasPrefix("  ") }.count)"
        b.toolTip = report(status)
    }

    func notify(_ title: String, _ body: String, sound: Bool) {
        if sound { NSSound(named: "Funk")?.play() }
        let c = UNMutableNotificationContent(); c.title = title; c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func later(_ t: Double = 1.0) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in self?.tick(first: true) } }
    func setRole(_ key: String, _ r: Role) { ud.set(r.rawValue, forKey: "role.\(key)"); tick(first: true) }
    func fixAudio() {
        guard let hp = status.first(.headphone), let ad = status.audioDev(for: hp) else { return }
        if ad.hasOut { setDefaultAudio(kAudioHardwarePropertyDefaultOutputDevice, ad.id) }
        if ad.hasIn { setDefaultAudio(kAudioHardwarePropertyDefaultInputDevice, ad.id) }
        tick(first: true)
    }
    func setAuto(_ v: Bool) { autoAudio = v; tick(first: true) }
    func setAlerts(_ v: Bool) { alerts = v; tick(first: true) }
    func gsmToggle() {
        let g = status.gsm
        if !g.running { gsmLaunch(); later(3); later(6) }            // it starts playing by itself when opened
        else if !g.remote { gsmQuit() }
        else { gsmSend(g.state == "stopped" ? "start" : "stop"); later(1.2); later(3) }
    }
    func gsmVolume(_ v: Double) { gsmSend("volume:\(v / 100)"); later(1.2) }
    func gsmShow() {
        if status.gsm.running, status.gsm.remote { gsmSend("show") } else { gsmLaunch() }
        NSRunningApplication.runningApplications(withBundleIdentifier: gsmID).first?.activate()
        popover.performClose(nil)
    }
    func gsmQuit() { NSRunningApplication.runningApplications(withBundleIdentifier: gsmID).forEach { $0.terminate() }; later(1.5) }
    func toggleLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch { let a = NSAlert(); a.messageText = "Login item set nahi hua"; a.informativeText = error.localizedDescription; a.runModal() }
        tick(first: true)
    }
    func copyReport() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report(status), forType: .string) }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
