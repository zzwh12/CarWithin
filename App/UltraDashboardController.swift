// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit

/// Session monitor and the receiver side of the simulated climate controls.
final class UltraDashboardController: UIViewController {
    let surface = H264Surface()
    var onVisibility: ((Bool) -> Void)?
    var onClimate: ((UltraVehicleState.Control, Any) -> Void)?
    var batteryReading: (() -> ANTBMSReading?)?
    var browserURL: String?
    var status: UltraDashboardStatus? { didSet { if isViewLoaded { refresh() } } }

    private let clusterLabel = UILabel(), climateLabel = UILabel(), counts = UILabel(), battery = UILabel()
    private let targetLabel = UILabel(), fanLabel = UILabel()
    private let target = UIStepper(), fan = UIStepper(), power = UISwitch(), compressor = UISwitch()
    private let zone = UISwitch(), fanPower = UISwitch()
    private var timer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = CWL("Ultra 仪表盘")
        view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView(), stack = UIStackView()
        scroll.translatesAutoresizingMaskIntoConstraints = false; stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll); scroll.addSubview(stack)
        stack.axis = .vertical; stack.spacing = 14
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.contentLayoutGuide.widthAnchor, constant: -32)
        ])
        surface.isUserInteractionEnabled = false; surface.backgroundColor = .black
        surface.layer.cornerRadius = 8; surface.clipsToBounds = true
        surface.heightAnchor.constraint(equalTo: surface.widthAnchor, multiplier: 480.0 / 1280.0).isActive = true
        style(clusterLabel); style(battery); style(climateLabel); style(counts)
        var mapViews: [UIView] = [clusterLabel, surface, battery]
        if let browserURL {
            var config = UIButton.Configuration.tinted()
            config.title = CWL("复制 Safari 副屏地址"); config.image = UIImage(systemName: "doc.on.doc")
            config.imagePadding = 8
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                UIPasteboard.general.string = browserURL
                UIAccessibility.post(notification: .announcement, argument: CWL("已复制"))
                self?.navigationItem.prompt = CWL("已复制") + " · " + browserURL
            })
            mapViews.append(button)
        }
        stack.addArrangedSubview(card(CWL("iPhone 仪表副屏"), mapViews))
        target.minimumValue = 16; target.maximumValue = 28; target.stepValue = 0.5
        fan.minimumValue = 0; fan.maximumValue = 7; fan.stepValue = 1
        bind(power, .power); bind(compressor, .compressor); bind(zone, .zone); bind(fanPower, .fanPower)
        target.addAction(UIAction { [weak self] _ in guard let self else { return }; self.onClimate?(.temperature, self.target.value) }, for: .valueChanged)
        fan.addAction(UIAction { [weak self] _ in guard let self else { return }; self.onClimate?(.fan, Int(self.fan.value)) }, for: .valueChanged)
        target.accessibilityLabel = CWL("驾驶席目标温度"); fan.accessibilityLabel = CWL("风量")
        stack.addArrangedSubview(card(CWL("模拟空调"), [
            climateLabel, row(label(CWL("空调电源")), power), row(label(CWL("压缩机")), compressor),
            row(label(CWL("驾驶席温控")), zone), row(targetLabel, target),
            row(label(CWL("风机")), fanPower), row(fanLabel, fan), counts
        ]))
        refresh()
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated); onVisibility?(true); refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refreshBattery() }
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated); timer?.invalidate(); timer = nil
        onVisibility?(false); surface.reset()
    }
    private func bind(_ toggle: UISwitch, _ control: UltraVehicleState.Control) {
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            if let toggle { self?.onClimate?(control, toggle.isOn) }
        }, for: .valueChanged)
    }
    private func style(_ label: UILabel) {
        label.font = .preferredFont(forTextStyle: .subheadline); label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel; label.numberOfLines = 0
    }
    private func label(_ text: String) -> UILabel { let l = UILabel(); l.text = text; return l }
    private func row(_ label: UILabel, _ input: UIControl) -> UIView {
        label.font = .preferredFont(forTextStyle: .body); label.numberOfLines = 0; label.adjustsFontForContentSizeCategory = true
        input.accessibilityLabel = input.accessibilityLabel ?? label.text
        let s = UIStackView(arrangedSubviews: [label, input]); s.spacing = 10; s.alignment = .center
        input.setContentHuggingPriority(.required, for: .horizontal)
        return s
    }
    private func card(_ title: String, _ children: [UIView]) -> UIStackView {
        let heading = label(title); heading.font = .preferredFont(forTextStyle: .headline); heading.accessibilityTraits.insert(.header)
        let s = UIStackView(arrangedSubviews: [heading] + children)
        s.axis = .vertical; s.spacing = 12; s.backgroundColor = .secondarySystemGroupedBackground
        s.layer.cornerRadius = 14; s.layer.cornerCurve = .continuous
        s.isLayoutMarginsRelativeArrangement = true; s.directionalLayoutMargins = .init(top: 14, leading: 14, bottom: 14, trailing: 14)
        return s
    }
    private func refreshBattery() {
        if let r = batteryReading?() {
            battery.text = CWL("ANT 电池 · {1}% · {2} V", [String(r.stateOfCharge), String(format: "%.1f", r.voltage)])
        } else { battery.text = CWL("ANT 电池 · 暂无实时读数") }
    }
    private func refresh() {
        refreshBattery()
        switch status?.cluster {
        case .unavailable: clusterLabel.text = CWL("本次连接未协商仪表副屏")
        case .offered: clusterLabel.text = CWL("已协商副屏，等待 iPhone 请求 111 视频流")
        case .listening: clusterLabel.text = CWL("iPhone 已请求副屏，等待视频连接")
        case .connected: clusterLabel.text = CWL("仪表副屏已连接，等待首个关键帧")
        case .playing: clusterLabel.text = CWL("正在接收 iPhone 仪表副屏")
        case nil: clusterLabel.text = CWL("等待 CarPlay 会话")
        }
        switch status?.climate {
        case .unavailable: climateLabel.text = CWL("本次连接未协商车辆状态协议")
        case .offered: climateLabel.text = CWL("已协商模拟空调，等待 iPhone 连接数据通道")
        case .connected: climateLabel.text = CWL("iPhone 已连接模拟空调")
        case nil: climateLabel.text = CWL("等待 CarPlay 会话")
        }
        let enabled = status?.climate == .connected || status?.climate == .offered
        let controls: [UIControl] = [power, compressor, zone, fanPower, target, fan]
        controls.forEach { $0.isEnabled = enabled }
        let s = status?.snapshot
        power.isOn = s?.power ?? false; compressor.isOn = s?.compressor ?? false
        zone.isOn = s?.zone ?? false; fanPower.isOn = s?.fanPower ?? false
        if let s { target.value = s.temperature; fan.value = Double(s.fan) }
        targetLabel.text = CWL("目标温度 · {1} °C", [enabled ? String(format: "%.1f", target.value) : "—"])
        fanLabel.text = CWL("风量 · {1} / 7", [enabled ? String(Int(fan.value)) : "—"])
        counts.text = CWL("iPhone 写入请求 {1} 次 · 已发送状态通知 {2} 次",
            [String(status?.writes ?? 0), String(status?.notifications ?? 0)])
        if let last = status?.lastCommand { counts.text?.append("\n" + CWL("最近请求：{1}", [last])) }
    }
}
