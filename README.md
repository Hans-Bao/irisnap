# Irisnap

> 光圈一合，咔嚓定格。—— 常驻菜单栏的 macOS 轻量截图工具。

Irisnap 的名字来自 **iris**（光圈）+ **snap**（快门一响）。按下快捷键，屏幕瞬间定格；拖拽圈选、单击选窗口、双击截全屏，确认后直接复制到剪贴板。交互参考微信截图，原生 Swift 编写，体积小、弹出快。

## 功能

- **全局快捷键**：默认 `⇧⌘A`，可在设置中自定义（无需辅助功能权限）
- **定格屏幕**：触发瞬间冻结所有显示器画面，再从容圈选
- **三种选取方式**
  - 拖拽：自由圈选区域，可拉伸边角、整体拖动、方向键微调（⇧ 加速）
  - 单击：自动识别并选中鼠标下的窗口
  - 双击：截取鼠标所在的整块屏幕
- **标注**：矩形、椭圆、箭头、画笔、马赛克、文字，三档粗细 + 六种颜色，⌘Z 撤销
- **完成 / 取消**：回车、⌘C、双击选区或点 ✓ 复制到剪贴板（含标注）；Esc 退出，右键依次取消工具 / 清除选区 / 退出
- **多屏 & Retina**：每块屏按自身像素倍率截取，混合缩放（1x + 2x）也保持清晰
- **常驻后台**：只在菜单栏显示光圈图标，支持登录时自动启动

## 安装

打开 `Irisnap-<版本>.dmg`，把 Irisnap 拖进「应用程序」。首次截图时按提示在
「系统设置 › 隐私与安全性 › 屏幕与系统录音」中允许 Irisnap，然后重启应用。

## 开发

需要 macOS 14+ 与 Swift 5.10+（Command Line Tools 即可，无需 Xcode）。

```bash
./scripts/setup-signing.sh   # 首次：创建项目内本地签名证书（.signing/，不进 git）
./scripts/build.sh           # 编译并打包 build/Irisnap.app
./scripts/make-dmg.sh        # 生成安装镜像 Irisnap-<版本>.dmg
swift scripts/make-icon.swift Resources/AppIcon.png   # 重新生成图标原图
```

> 使用固定签名证书后，重新编译不会让屏幕录制授权失效；ad-hoc 签名则每次都需重新授权。

### 目录结构

```
Sources/Irisnap/
  AppDelegate.swift        菜单栏图标与菜单
  HotKeyManager.swift      全局快捷键（Carbon RegisterEventHotKey）
  Shortcut.swift           快捷键模型、持久化、键名显示
  ScreenGrabber.swift      ScreenCaptureKit 多屏截图、窗口列表、权限、剪贴板
  CaptureController.swift  截图会话与每屏遮罩窗口
  OverlayView.swift        圈选 / 移动 / 缩放、标注交互、尺寸提示、导出合成
  Annotation.swift         标注模型与绘制（屏幕预览与导出共用）、马赛克
  Toolbar.swift            工具栏、粗细/颜色面板、标注画布
  SettingsWindow.swift     设置窗口与快捷键录制
Resources/                 Info.plist、应用图标
scripts/                   构建、签名、打包、图标生成脚本
```

## 路线图

- [x] 标注工具：矩形、椭圆、箭头、画笔、马赛克、文字、撤销
- [ ] 保存到文件（自定义目录、时间戳命名）
- [ ] 放大镜取色
- [ ] 钉在桌面、文字识别（OCR）、截图历史

## 许可协议

Irisnap 采用 [PolyForm Noncommercial License 1.0.0](LICENSE.md) 授权：

- ✅ 允许个人使用、学习研究、非营利组织使用，以及在上述范围内修改和分发
- ❌ **任何商业用途**（包括在公司内部用于商业业务、集成进商业产品、付费分发等）**须事先获得作者书面授权**

如需商业授权，请通过 [GitHub Issues](https://github.com/Hans-Bao/irisnap/issues) 联系作者 [@Hans-Bao](https://github.com/Hans-Bao)。

Copyright © 2026 Hans-Bao. All rights reserved except as granted under the license above.
