//
//  QianchuanWebViewController.swift
//  Reynard
//
//  千川管家按需调出的「内嵌网页」：
//  管家是 App 根界面，浏览器外壳（地址栏/标签栏/菜单）不外露；
//  只有登录扫码、建计划兜底这类必须用网页的场景，才全屏推出这一页，
//  顶部仅保留「返回管家 / 标题 / 刷新」。
//
//  这里开的是独立 GeckoSession，和主浏览器共用同一个引擎与登录 profile，
//  所以 Cookie、内置千川扩展都在；关闭即销毁，不影响底下管家和主标签。
//

import GeckoView
import UIKit

final class QianchuanWebViewController: UIViewController {

    private let sessionManager: SessionManager
    private let startURL: String

    private var session: GeckoSession?
    private var didClose = false

    private let topBar = UIView()
    private let backButton = UIButton(type: .system)
    private let reloadButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let divider = UIView()
    private let geckoView = GeckoView()

    init(sessionManager: SessionManager,
         url: String = "https://qianchuan.jinritemai.com/") {
        self.sessionManager = sessionManager
        self.startURL = url
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .coverVertical
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureChrome()
        configureWebSession()
    }

    // MARK: - 顶部细栏

    private func configureChrome() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = QCStyle.card
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = QCStyle.hairline

        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setTitle("‹ 返回管家", for: .normal)
        backButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        backButton.setTitleColor(QCStyle.accent, for: .normal)
        backButton.addTarget(self, action: #selector(closeWeb), for: .touchUpInside)

        reloadButton.translatesAutoresizingMaskIntoConstraints = false
        reloadButton.setTitle("刷新", for: .normal)
        reloadButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        reloadButton.setTitleColor(QCStyle.accent, for: .normal)
        reloadButton.addTarget(self, action: #selector(reloadPage), for: .touchUpInside)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "千川网页"
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = QCStyle.title
        titleLabel.textAlignment = .center

        geckoView.translatesAutoresizingMaskIntoConstraints = false
        geckoView.backgroundColor = .systemBackground

        view.addSubview(topBar)
        topBar.addSubview(backButton)
        topBar.addSubview(titleLabel)
        topBar.addSubview(reloadButton)
        topBar.addSubview(divider)
        view.addSubview(geckoView)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            backButton.leadingAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            backButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            reloadButton.trailingAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            reloadButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: reloadButton.leadingAnchor, constant: -8),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.centerXAnchor),
            titleLabel.topAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.topAnchor, constant: 10),
            titleLabel.bottomAnchor.constraint(equalTo: topBar.safeAreaLayoutGuide.bottomAnchor, constant: -10),

            divider.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),

            geckoView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            geckoView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            geckoView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            geckoView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // MARK: - 网页会话

    private func configureWebSession() {
        // 和 LinkPreviewViewController 同一套手动会话：不进 TabManager、不显示标签栏。
        let webSession = sessionManager.createSession(
            url: startURL,
            tabID: nil,
            isPrivate: false,
            opening: .manual,
            delegates: SessionDelegates()
        )
        sessionManager.open(webSession)
        geckoView.session = webSession
        sessionManager.activate(webSession)
        webSession.load(startURL)
        session = webSession
    }

    @objc private func reloadPage() {
        session?.reload()
    }

    @objc private func closeWeb() {
        dismiss(animated: true) { [weak self] in
            self?.teardownSession()
        }
    }

    /// 关闭即释放：GeckoView 解绑、会话停用并关闭，避免后台留一个千川页面持续轮询。
    private func teardownSession() {
        guard !didClose else { return }
        didClose = true
        geckoView.session = nil
        guard let webSession = session else { return }
        sessionManager.deactivate(webSession)
        sessionManager.close(webSession)
        session = nil
    }
}
