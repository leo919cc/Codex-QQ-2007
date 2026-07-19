# Codex QQ 2007 for macOS

把 macOS 上的 Codex Desktop 重构成 Windows XP 时代的 QQ2007 桌面客户端风格，同时保留 Codex 原生项目、任务、消息、代码块、Diff、审批与输入功能。

> 非 OpenAI、Tencent 或 QQ 官方项目。本项目不修改 Codex.app、`app.asar` 或代码签名。

## 当前版本

- 版本：`1.8.0`
- 静态与模拟测试环境：macOS 26.3、Apple M4；Codex Desktop 26.715.31925 的真实安装验收尚未执行
- 主预设：`preset-codex-1907-deep`
- 视图：QQ2007 深度仿制 / 原版 Codex
- 旧的 `preset-codex-1907-compatible` 已移除

## 主要效果

- XP Luna 蓝色标题栏与 Office 2003 风格工具栏
- 稳定的左侧项目、中央会话、右侧好友三栏布局
- 彩色 16×16 / 24×24 位图风格图标
- Codex 原生消息结构，仅给真实代码块增加复古框体
- 可收起的 Codex 好友、宠物、在线状态与可替换 QQ 秀
- 顶部「换肤」在深度仿制版与原版 Codex 间切换
- 昵称、签名、等级、状态、宠物和 QQ 秀可本地个性化
- 一键验证与一键恢复官方外观

## 效果预览

当前发布快照与发行归档不包含真实 Codex 界面截图，避免项目名、任务标题、文件名或账号信息随新版本公开。此前上游 Git 历史曾包含已删除的界面截图，标准 fork 仍会保留这些历史对象；需要完全不带旧截图的仓库时，应另建 clean-history 独立仓库。安装后可用本地验证命令检查皮肤状态；可安装的纯背景位于 `macos/presets/preset-codex-1907-deep/`。

## 安装

先正常启动一次 Codex，随后完全退出 Codex：

```bash
git clone https://github.com/leo919cc/Codex-QQ-2007.git
cd Codex-QQ-2007/macos
./scripts/install-dream-skin-macos.sh --no-launch

~/.codex/codex-dream-skin-studio/scripts/switch-theme-macos.sh \
  --id preset-codex-1907-deep --no-apply

~/.codex/codex-dream-skin-studio/scripts/start-dream-skin-macos.sh \
  --restart-existing
```

安装脚本会在桌面创建启动、定制、验证和恢复入口。也可以直接双击 `macos/Install Codex Dream Skin.command`。

### 上面三条脚本分别做什么

| 命令 | 作用 | 是否立即改变 Codex 界面 |
|------|------|------------------------|
| `install-dream-skin-macos.sh --no-launch` | 安装换肤引擎，但不启动 Codex | 否 |
| `switch-theme-macos.sh --id preset-codex-1907-deep --no-apply` | 把“当前选中的主题”设为 QQ2007 深度预设 | 否，只保存选择 |
| `start-dream-skin-macos.sh --restart-existing` | 用换肤引擎启动 Codex，并应用刚才选中的主题 | 是 |

其中 `--no-apply` 的含义是“只选择主题，暂时不应用”。它适合首次安装：先确定主题，再由下一条 `start-dream-skin-macos.sh` 统一启动和应用。

如果 Codex 已经通过换肤引擎启动，可以省略 `--no-apply`，直接热切换主题：

```bash
~/.codex/codex-dream-skin-studio/scripts/switch-theme-macos.sh \
  --id preset-codex-1907-deep
```

这时脚本会保存主题并立即刷新正在运行的 Codex；通常不需要重启。

> `switch-theme-macos.sh` 负责选择主题包；界面顶部的「换肤」按钮负责在同一个 QQ2007 主题包内切换“深度仿制版 / 原版 Codex”。这是两个不同层级的操作。

## 换肤

深度仿制版顶部工具栏的「换肤」进入原版 Codex。原版左上角保留一个小型「换肤」按钮，用于返回深度仿制版。选择保存在本机，应用重启和热重载后仍然有效。

## 个性化

```bash
~/.codex/codex-dream-skin-studio/scripts/personalize-codex-2007-macos.sh \
  --nickname "Codex 用户" \
  --signature "保持好奇，持续构建。" \
  --level "LV01" \
  --status online \
  --assistant "/path/to/pet.png" \
  --qq-show "/path/to/qq-show.png"
```

所有参数均可单独使用。状态只接受 `online`、`busy`、`offline`。更多说明见 [Codex 2007 使用文档](./docs/CODEX-1907.md)。

## 验证、恢复外观与卸载

```bash
cd macos
npm test

./scripts/verify-dream-skin-macos.sh

./scripts/restore-dream-skin-macos.sh \
  --restore-base-theme --restart-codex
```

上面的恢复命令及菜单栏里的「恢复官方外观（保留工具）」只恢复 Codex
官方外观；换肤引擎、SwiftBar 插件、桌面入口和本机私有主题仍会保留，方便以后再次启用。

需要完整卸载时，从已安装引擎执行：

```bash
~/.codex/codex-dream-skin-studio/scripts/restore-dream-skin-macos.sh \
  --uninstall --restart-codex
```

`--uninstall` 会先恢复官方外观与原有 SwiftBar 插件目录设置，然后只删除项目拥有的
`~/.codex/codex-dream-skin-studio`、SwiftBar 插件、带项目标记的桌面入口，以及
`~/Library/Application Support/CodexDreamSkinStudio` 内的私有主题和图片。它不会卸载
SwiftBar.app，也不会删除无项目标记的桌面文件。

## 目录

```text
docs/                   QQ2007 使用说明
macos/assets/           CSS、注入模板与原创位图图标
macos/presets/          QQ2007 深度预设及抽象回退预设
macos/scripts/          安装、启动、注入、验证、个性化与恢复
macos/tests/            单元测试和回归测试
macos/menubar/          可选 SwiftBar 菜单栏入口
```

## 安全边界

- macOS 运行时使用只在父子进程间存在的 CDP pipe，不开放 localhost 调试端口，也没有 TCP/WebSocket 回退。
- 不修改官方 Codex 二进制、安装包或签名。
- 不采集、不输出或改写 API Key、Base URL 与模型供应商配置；安装器只选择性备份 Codex 外观键。
- 用户图片只在本机重编码；导入副本会移除 EXIF、XMP、GPS、注释和色彩配置等附加元数据，不保留外部原图副本。
- 状态、日志和主题文件使用当前用户私有权限；验证只返回并记录布尔结果、计数与版本，不返回或保存页面文本、目标 URL/标题和界面截图。
- 应用升级可能改变原生 DOM；升级后请先运行 Verify。

## 来源与许可

本项目基于 [Fei-Away/Codex-Dream-Skin](https://github.com/Fei-Away/Codex-Dream-Skin) 的 macOS 运行引擎继续开发，软件代码沿用 MIT License。

QQ2007 深度预设中的背景、宠物和 QQ 秀为本项目生成的虚构素材，不包含 Tencent 官方企鹅或 QQ 客户端资源。`Codex`、`OpenAI`、`QQ`、`Tencent` 及相关标识归各自权利人所有。详见 [NOTICE](./NOTICE.md)。
