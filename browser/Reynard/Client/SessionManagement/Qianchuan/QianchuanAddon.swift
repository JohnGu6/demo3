//
//  QianchuanAddon.swift
//  Reynard
//
//  把「千川计划助手」做成内置扩展：跟 GeckoView.framework 的资源一起打包，
//  首次启动自动装好并启用，用户在「附加组件」里看到的是已安装状态，
//  不需要自己找 xpi、也不会被签名策略拦住。
//

import Foundation
import GeckoView

enum QianchuanAddon {
    static let extensionID = "qianchuan-helper@local"

    /// 必须和 Resources/extensions/qianchuan/manifest.json 里的 version 一致。
    /// 换了扩展代码就一起改：装过旧版的机器会先卸掉再按新资源装一次，
    /// 否则 Gecko 会一直用 profile 里缓存的老 JS，新功能点了没反应。
    static let bundledVersion = "0.5.0"

    /// 千川控制台入口（计划列表要带 aavid，这里只给控制台首页）。
    static let consoleURL = "https://qianchuan.jinritemai.com"

    /// 引擎资源里放扩展的目录，由 Scripts/AddGecko.sh 拷贝进去。
    private static let resourceLocation = "resource://app/extensions/qianchuan/"

    private static var installed = false

    /// 启动时装一次，装过就直接返回。
    static func installIfNeeded() async {
        if installed {
            return
        }
        installed = true

        // addon(byID:) 返回 Addon?，try? 在 Swift 5 起会把双层可选压平，
        // 所以这里直接绑成 Addon，不能再解一次。
        if let existing = try? await AddonRuntime.shared.addon(byID: extensionID) {
            if existing.metaData.version != bundledVersion {
                // 资源里的扩展换过版本。Gecko 会把内置扩展的 JS 缓存在 profile 里，
                // 光改 resource:// 下的文件不会生效，必须先让它重新读一次资源。
                NSLog("Qianchuan: 扩展版本 %@ → %@，先尝试原地更新", existing.metaData.version, bundledVersion)
                if let refreshed = try? await AddonRuntime.shared.update(existing),
                   refreshed.metaData.version == bundledVersion {
                    _ = try? await AddonRuntime.shared.enable(refreshed, source: .app)
                    QianchuanController.shared.setExtensionStatus("扩展：已更新到 " + bundledVersion)
                    NSLog("Qianchuan: 内置扩展已更新 %@", refreshed.metaData.version)
                    return
                }
                // 原地更新不认（内部还是老 JS）就卸掉重装
                do {
                    try await AddonRuntime.shared.uninstall(existing)
                } catch {
                    NSLog("Qianchuan: 卸载旧版失败 %@", "\(error)")
                }
            } else {
                if existing.metaData.enabled {
                    QianchuanController.shared.setExtensionStatus("扩展：已安装并启用 " + bundledVersion)
                    return
                }
                do {
                    _ = try await AddonRuntime.shared.enable(existing, source: .app)
                    QianchuanController.shared.setExtensionStatus("扩展：已安装，本次已启用")
                } catch {
                    QianchuanController.shared.setExtensionStatus("扩展已安装但启用失败：\(error.localizedDescription)")
                }
                return
            }
        }

        do {
            let addon = try await AddonRuntime.shared.ensureBuiltIn(
                location: resourceLocation,
                id: extensionID
            )
            _ = try? await AddonRuntime.shared.enable(addon, source: .app)
            QianchuanController.shared.setExtensionStatus("扩展：刚装好并启用 " + bundledVersion)
            NSLog("Qianchuan: 内置扩展已就绪 %@ %@", addon.id, addon.metaData.version)
        } catch {
            QianchuanController.shared.setExtensionStatus("扩展安装失败：\(error.localizedDescription)")
            NSLog("Qianchuan: 内置扩展安装失败 %@", "\(error)")
        }
    }
}
