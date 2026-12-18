//
//  BrowserViewController+PageActions.swift
//  Reynard
//
//  Created by Minh Ton on 23/11/26.
//

import GeckoView
import UIKit

extension BrowserViewController {
    // MARK: - Find in Page
    
    func showFindInPage() {
        guard tabManager.selectedTab != nil else {
            return
        }
        
        browserChrome.showActionBar(.findInPage(), animated: true)
    }
    
    // MARK: - Reader
    
    func showReader() {
        guard let tab = tabManager.selectedTab else {
            return
        }
        
        guard tab.state.readerMode.isActive else {
            _ = tabManager.readerMode.enter(in: tab)
            return
        }
        
        let controller = ReaderSettingsViewController(
            tabID: tab.id,
            tabManager: tabManager,
            readerMode: tabManager.readerMode
        )
        controller.onFindInPage = { [weak self] in
            guard let self,
                  self.tabManager.selectedTab === tab else {
                return
            }
            
            self.browserChrome.showActionBar(.findInPage(), animated: true)
        }
        
        controller.configurePresentation(asPopover: browserLayout.chromeMode == .pad)
        if controller.modalPresentationStyle == .pageSheet {
            controller.onVisibilityChanged = { [weak self] visible in
                guard let self else {
                    return
                }
                
                if visible {
                    self.toolbarController.collapseBottomToolbar()
                } else if !self.browserChrome.isShowingFindInPage {
                    self.toolbarController.restoreBottomToolbar()
                }
            }
        }
        
        if let popover = controller.popoverPresentationController {
            let sourceButton = browserChrome.addressBar.addressBarButton
            popover.sourceView = sourceButton
            popover.sourceRect = sourceButton.bounds
            popover.permittedArrowDirections = [.up, .down]
            popover.delegate = controller
        }
        
        present(controller, animated: true)
    }
    
    // MARK: - 千川计划
    
    /// 千川管家：这个 App 的主界面。
    /// 面板是铺满整个浏览器视图的子控制器，浏览器（地址栏/标签栏/网页）全在它下面，
    /// 用户平时看不到浏览器；只有点面板左上角「网页」时才把网页调出来用一下。
    func showQianchuan() {
        if let host = qianchuanHost {
            host.view.isHidden = false
            qianchuanReturnButton.isHidden = true
            view.bringSubviewToFront(host.view)
            view.endEditing(true)
            return
        }
        mountQianchuanPanel()
    }
    
    /// 装上主界面（只装一次，之后靠 isHidden 来回切）。
    /// 主界面是 QianchuanTabController：工作台 / 计划 / 数据 / 监控 / 我的，
    /// 浏览器整个被它盖住；只有点「网页」时才把 Reynard 调出来。
    func mountQianchuanPanel() {
        guard qianchuanHost == nil else {
            return
        }
        let tabs = QianchuanTabController(session: tabManager.selectedTab?.session)
        tabs.onRequestWeb = { [weak self] in
            self?.showQianchuanWebMode()
        }
        tabs.view.frame = view.bounds
        tabs.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(tabs)
        view.addSubview(tabs.view)
        tabs.didMove(toParent: self)
        qianchuanTabs = tabs
        qianchuanHost = tabs
        installQianchuanReturnButton()
        view.endEditing(true)
    }
    
    /// 「网页」：把浏览器调出来（登录、扫码、看原始页面），右下角留一个「管家」按钮随时回主界面。
    func showQianchuanWebMode() {
        guard let host = qianchuanHost else {
            return
        }
        host.view.isHidden = true
        if let tabs = qianchuanTabs, tabs.isViewLoaded {
            tabs.updateSession(tabManager.selectedTab?.session)
        }
        installQianchuanReturnButton()
        qianchuanReturnButton.isHidden = false
        view.bringSubviewToFront(qianchuanReturnButton)
        refreshAddressBar()
    }
    
    /// 网页模式下的「管家」悬浮按钮：不占地址栏，点一下直接盖回主界面
    func installQianchuanReturnButton() {
        let button = qianchuanReturnButton
        guard button.superview == nil else {
            return
        }
        button.setTitle("管家", for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = UIColor(red: 0.87, green: 0.25, blue: 0.25, alpha: 0.94)
        button.layer.cornerRadius = 20
        button.layer.cornerCurve = .continuous
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.22
        button.layer.shadowRadius = 8
        button.layer.shadowOffset = CGSize(width: 0, height: 3)
        button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        button.addTarget(self, action: #selector(returnToQianchuan), for: .touchUpInside)
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -96)
        ])
    }
    
    @objc func returnToQianchuan() {
        showQianchuan()
    }
    
    // MARK: - Page Zoom
    
    func showPageZoom() {
        guard let selectedTab = tabManager.selectedTab else {
            return
        }
        
        browserChrome.setPageZoomLevel(selectedTab.session.settings.pageZoom.level)
        browserChrome.showActionBar(.pageZoom, animated: true)
    }
    
    func setSelectedPageZoomToPreviousLevel() {
        setSelectedPageZoomLevel(browserChrome.previousPageZoomLevel())
    }
    
    func setSelectedPageZoomToNextLevel() {
        setSelectedPageZoomLevel(browserChrome.nextPageZoomLevel())
    }
    
    func setSelectedPageZoomLevel(_ level: Int) {
        guard let selectedTab = tabManager.selectedTab,
              let url = selectedTab.url else {
            return
        }
        
        browserChrome.setPageZoomLevel(level)
        sessionManager.setPageZoom(level, of: selectedTab.session, for: url, tabID: selectedTab.id)
    }
    
    // MARK: - Error Page
    
    func performErrorPageAction(_ action: WebContentErrorView.Action) {
        guard let tab = tabManager.selectedTab,
              let loadError = tab.state.loadError else {
            return
        }
        
        switch action {
        case .back:
            tabManager.goBack()
        case .retry:
            if !tab.session.isOpen() {
                tabManager.selectTab(tab)
            } else {
                tab.session.reload()
            }
        case let .openLink(url):
            let tab = tabManager.createTab(selecting: true, target: .afterSelected)
            tabManager.browse(to: url.absoluteString, in: tab)
        case .acceptCertificate, .continueHTTP:
            let succeeded = action == .acceptCertificate
            ? tab.session.addCertException(for: loadError)
            : tab.session.reloadWithHttpsOnlyException(for: loadError)
            
            if !succeeded {
                let alert = UIAlertController(
                    title: NSLocalizedString("Unable to Open Page", comment: ""),
                    message: NSLocalizedString("Try Again", tableName: "WebContentErrorLocalizable", comment: ""),
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
                present(alert, animated: true)
            }
        }
    }
}
