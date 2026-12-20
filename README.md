# WordNote

macOS 桌面单词组件。看文章时选中单词 → 一键收进单词书 → 桌面上像备忘录一样一行一行复习，点单词弹例句。

需求以 `Mumu/Word Note APP/WordNote-需求合并版.md` 为准。

## 结构

- `WordNoteApp/WordNoteApp.swift` — 入口、桌面组件窗口（NSPanel）、菜单栏
- `WordNoteApp/WidgetView.swift` — 组件界面：一行一个词、三个小点、例句气泡
- `WordNoteApp/MainViews.swift` — App 主窗口：单词本 / 单词详情、故事（第二版）、词典、设置
- `WordNoteApp/Capture.swift` — 全局快捷键、辅助功能读选中文字和来源句、右键“服务”、小提示
- `WordNoteApp/WordStore.swift` — 单词本数据（`~/Library/Application Support/WordNote/words.json`）
- `WordNoteApp/Dictionary.swift` — 词典查询、变形还原、意思压缩
- `WordNoteApp/DictImporter.swift` — 导入 MDict .mdx / 文本词表
- `WordNoteApp/ecdict.db` — 内置词典，由 [ECDICT](https://github.com/skywind3000/ECDICT)（MIT）裁剪：常用单词 + 常用短语，约 68 万条
- `Support/Info.plist` — 右键菜单“加入单词书”的服务声明

## 编译

```
xcodebuild -project WordNote.xcodeproj -scheme WordNote -configuration Release -derivedDataPath build ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
```

签名：
- 自己用的：编译后用本机的 Apple Development 证书签一次（`codesign --force --deep --sign <证书> WordNote.app`），再装到 `/Applications/WordNote.app`；这样重新编译后权限不会失效。项目文件夹里不放成品 app（只在 `build/` 里）
- 发给朋友的 `WordNote.zip` 里是本机临时签名（不带个人证书信息）
