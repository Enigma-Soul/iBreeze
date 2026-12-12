# iBreeze 开发指南

## 项目结构

- iBreeze 是 iOS 18+ 漫画阅读器，使用 Swift 6、SwiftUI 和 JavaScriptCore。界面按功能放在 `iBreeze/Features`，共享组件放在 `iBreeze/DesignSystem`。
- `iBreeze/PluginKit` 实现 Breeze 插件契约。先查 [插件文档](https://deretame.github.io/plugin-dev-docs/) 与现有测试。插件的安装记录由 PluginStore 保存，运行时由 PluginRegistry 管理。更新可能保留 UUID。
- 视图模型采用 `@MainActor @Observable`。异步调用恢复后检查当前选择是否仍有效。iOS 26 专属 API 需要可用性判断和旧系统回退。
- 使用英文标识符、中文注释和中文 Conventional Commits。新增类型通常独立成文件。

## 验证

在安装 Xcode 和 XcodeGen 的 macOS 上运行以下命令。工程由 project.yml 生成，新增源码和测试分别放到 iBreeze 和 iBreezeTests 下。

```sh
xcodegen generate
xcodebuild test -project iBreeze.xcodeproj -scheme iBreeze -destination 'platform=iOS Simulator,name=iPhone 17'
```

离线测试优先使用临时 PluginStore 和本地插件。联网冒烟测试的开关见 .github/workflows/build.yml。缺少 Xcode 时运行 git diff --check，并查看 GitHub Actions 的编译与测试结果。

## 提交与发布

- 从 develop 切工作分支，合入 develop 后再从 develop 向 main 提 PR。不要直接推送 main。
- 每次发布在 CHANGELOG.md 顶部增加一个版本块，按功能分组写中文更新说明。同步 project.yml 中的 MARKETING_VERSION，保留 CURRENT_PROJECT_VERSION。
- 涉及代码的 develop、main 推送和目标为这两个分支的 PR 会触发构建。推送到 main 才会触发发布任务。
