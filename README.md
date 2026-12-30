# Glance

Select. Ask. Done. — macOS 26+ 菜单栏划词助手。

在任意应用选中文字，工具栏在选区附近浮现，提供 AI 搜索、翻译、总结、复制四项功能；AI 功能展开为支持多轮对话的浮窗。Swift 6 + SwiftUI + AppKit + Liquid Glass，无第三方运行时依赖。

## 安装

1. 从 [Releases](https://github.com/ywfsw/Glance/releases) 下载 `Glance-v0.0.1-beta-macOS.dmg`，双击挂载，把 `Glance` 拖到 `Applications` 快捷方式（也可下载同名 `.zip` 解压后移动 `Glance.app`）。
2. 首次打开时右键选择「打开」；若提示无法验证开发者，在「系统设置 → 隐私与安全性」中允许，或执行 `xattr -dr com.apple.quarantine /Applications/Glance.app`。
3. 在菜单栏打开「设置 → 通用」，启用划词工具栏，并按提示在「系统设置 → 隐私与安全性 → 辅助功能」授权。

提供的是本地开发签名构建（未公证），仅用于试用；正式分发需自行配置 Developer ID 签名与公证。

## 开发

使用 Xcode 打开 `Glance.xcodeproj`，选择 Glance / My Mac，按 ⌘R。工程使用 Swift 6 模式、系统框架和本地签名，不依赖包管理器。不要同时运行 Release 和 Xcode 中的副本。

## 首次运行

1. 在菜单栏打开「设置 → 通用」，启用「划词时显示工具栏」。Glance 启动时自动检查辅助功能权限；在「系统设置 → 隐私与安全性 → 辅助功能」允许当前安装的 Glance.app 后，离开系统设置即自动更新。不同路径或重新签名可能需要重新授权。开机自启使用系统登录项；若系统拒绝注册，请检查「系统设置 → 通用 → 登录项与扩展」，移除已失效的旧版 Glance 条目后重试。
2. 在 TextEdit 选中一段文字，试用复制。普通划词和复制不需要 AI 配置。目标应用没有提供 AX 选文时不会模拟复制。
3. 在设置 → AI 服务中选择方式。新安装默认「ChatGPT 登录」，已有有效地址和模型的用户继续使用「自定义 API」。切换方式不会删除密钥或自动转发请求。继续历史对话时，相关上下文会发送至当前选择的服务。
   - **ChatGPT 登录**：点击「继续使用 ChatGPT」，在系统浏览器中授权 Glance 使用订阅额度。无需外部程序；旧版授权不会迁移。仅登录期间在 127.0.0.1 临时监听随机端口，5 分钟超时。校验 ID Token 后将凭据存入系统钥匙串。登录或手动刷新时获取模型，首次生成若没有模型也会获取列表。通过 `https://api.openai.com/v1/responses` 流式生成，`store: false`。退出时尝试撤销授权并删除本地令牌，保留安装标识和客户端 ID 供后续登录。[订阅共享预览](https://developers.openai.com/siwc/token-sharing-open-source)适用于符合条件的开源、本地应用；分发前需确认资格。
   - **自定义 API**：填写 Base URL（例如 `https://example.com/v1`，不含 `/chat/completions`）和 Model，再填写 API Key。密钥按服务地址存入钥匙串，更换地址不会沿用旧密钥。仅允许 HTTPS 或本机 HTTP。测试连接会发送短请求，可能产生费用。
4. AI 搜索、翻译、总结会发送原文；追问包含对话上下文。ChatGPT 模式仅在 AI 搜索及其追问中提供原生 web_search，模型按需检索，查询可能发给搜索服务。引用来自服务返回的 URL 标注，随历史本地保存。未检索时显示未联网；若服务在请求阶段明确拒绝搜索工具，会去掉工具重试一次。自定义 API 不启用联网工具。历史默认本机保存；关闭保存不会删除旧记录。清空需确认。

## 验证

```sh
xcodebuild -scheme Glance -destination 'platform=macOS' build test
xcodebuild -scheme Glance -configuration Release -destination 'platform=macOS' build
```

自动测试使用私有剪贴板、内存 SwiftData 和本地流数据及模拟授权回调，不验证真实服务、授权或其他应用的 Accessibility 支持。

人工验收：

- Safari、Chrome、TextEdit、备忘录、Preview、微信、飞书、VS Code、Cursor、Terminal：分别记录拖选、双击、三击、跨行和连续划词；测试普通单击、密码框、自身窗口应不弹出。检查原应用焦点、原始空白字符、Esc 与点击外部。
- 测试副屏负坐标、屏幕边缘、全屏及 Spaces；检查浅色、深色、增强对比度、减少透明度和减少动态效果。
- 用受控服务测试错误、断流、停止、重新生成、中文输入法、Shift+Enter、追问与手动回滚；检查关闭窗口后服务端连接终止。重启后恢复对话，验证关闭保存、删除、清空及开机启动。
- 登录项及分发测试前将构建安装到稳定路径。正式分发需配置开发团队及 Developer ID Application，归档、签名、公证并装订票据；本地 ad hoc 构建不是分发包。

## 开源协议

[MIT License](LICENSE)。可自由使用、修改、再分发与商用，保留版权声明即可。
