# 实施计划：快捷键系统、双面板布局、数据模型

> 状态：决定已定稿（2026-12-11），等开工。原来标【待确认】的地方已改成 **【已定】**。
> 参考来源：老项目 `CatCommander-avalonia`，主要是 `ShortcutsSettings`、`GlobalShortcutGuard`、`libcat`、`shortcuts.md`，以及 README 里的 "Lessons learned"。
>
> **目标用户**：资深用户，有一定编程能力，熟练使用命令行。因此做取舍时，优先考虑能力和可配置性，其次才是开箱即用的友好度。

## 决定一览

| # | 决定 |
|---|---|
| A | 核心逻辑放在本地 Swift Package（`CatCore`）里 |
| B | 配置文件：`~/.config/catcommander/config.yaml`（如果设置了 `$XDG_CONFIG_HOME`，就用它下面的 `catcommander/`） |
| C | 系统级快捷键拦截（第 2 级）**默认开启** |
| D | Tab：只有 tab 列表，所有 tab 共用一个视图 |
| E | 路径选择器：popover 里放 NSBrowser，Finder 分栏视图那样的多列浏览 |
| F | `.app` 等包：当文件显示，Enter 用默认程序打开；用右键菜单（或快捷键）进入包内部，就像 TC 里可以打开 exe，也可以进到 exe 内部 |
| G | 内置压缩包插件：ZIPFoundation 负责 zip，PLzmaSDK 负责 7z |
| H | 插件只用编译期注册。不做外部命令行适配器：输出格式不稳定，还依赖外部程序是否安装、版本是否兼容 |
| I | 原生外观（系统颜色，支持深色模式） |
| J | YAML 里的命令名用 camelCase |
| — | 最低系统版本先定 macOS 14。如果某个需要的 API 只在更高版本才有，或者兼容旧版本代价太大，就直接提到 15 或更高，并在这里记下原因 |

## 0. 总体结构

仿照老项目 `libcat` 和 UI 分离的做法，拆成两层：

```
CatCommander.xcodeproj
CatCommander/                  App target（AppKit，只放 UI 和 macOS 交互）
  App/          main.swift, AppDelegate, CatApplication（NSApplication 子类，拦截按键）
  Commands/     CommandDispatcher, 菜单/工具栏生成, 系统快捷键拦截
  MainWindow/   主窗口, NSSplitView
  Panel/        PanelViewController, TabBar, PathBar, QuickAccessBar, StatusBar
  FileList/     FileListViewController, FileOutlineView, 单元格, 图标缓存
Packages/CatCore/              本地 Swift Package（不依赖 AppKit，可以单独跑测试）
  Sources/CatCore/             模型、Provider、Listing、Keymap、配置
  Sources/CatArchiveZip/       内置压缩包插件：zip
  Sources/CatArchive7z/        内置压缩包插件：7z
  Tests/CatCoreTests/          Swift Testing 单元测试
```

- **【已定 A】核心逻辑放在本地 Swift Package 里**：用 `swift test` 几秒就能跑完，而且编译器保证核心层不会依赖 AppKit。
- 第三方依赖越少越好。本轮计划只加 3 个，都是 MIT 许可，加之前我会再核对一遍许可证和维护状态：
  - **Yams**：解析 YAML。
  - **ZIPFoundation**：读写 zip。
  - **PLzmaSDK**：读 7z，支持加密。
- 日志用系统的 `os.Logger`，可以在"控制台" App 里看。不引入 NLog 那类库。

## 1. 快捷键系统

### 1.1 命令和默认配置

- `Command` 枚举对应老项目的 `Operation`：每个可以绑定快捷键的动作一个值，同时也是 YAML 里的键名。
- 先把老项目的全部命令都定义出来，但只给本轮实现的命令接上处理函数。还没实现的命令在菜单和工具栏里显示为不可用。
- `KeyChord` 表示一个组合键（修饰键加按键），负责解析和格式化 `"Cmd+Shift+B"`、`"F5"`、`"Ctrl+Tab"` 这类字符串。
  - 修饰键接受这些写法：`Cmd`/`Command`、`Ctrl`/`Control`、`Opt`/`Option`/`Alt`、`Shift`。
  - 匹配时，功能键和方向键按 keyCode 判断，可打印字符按"去掉修饰键后的字符"判断。这样换了键盘布局（比如 AZERTY）也能正确匹配。
- 默认键位直接沿用老项目的 macOS 表，下面列出本轮会用到的：

| 命令 | 默认键 | 本轮实现 |
|---|---|---|
| goIntoCurrentFolder | `Enter`, `Right` | ✅ |
| goBackToParentFolder | `Left` | ✅ |
| goBackInHistory / goForwardInHistory | `Alt+Left` / `Alt+Right` | ✅ |
| gotoFirstItem / gotoLastItem | `Home` / `End` | ✅ |
| toggleMark（标记，光标不动；在文件夹上同时计算总大小，显示在大小列） | `Space` | ✅ |
| selectAndMoveDown / selectAndMoveUp（标记并移动，TC 的 Insert） | `Shift+Down`, `Insert` / `Shift+Up` | ✅ |
| selectAll / clearSelection / reverseSelection | `Cmd+A` / `Escape` / `Cmd+Shift+R` | ✅ |
| 快速过滤（在列表里直接输入字符；见下方说明） | 任意未绑定的可打印字符 | ✅ |
| expandCurrentFolder / expandSelectedFolders | `Cmd+B` / `Cmd+Shift+B` | ✅ |
| toggleViewMode（列表 ↔ 树） | `Cmd+T` *(新增)* | ✅ |
| refresh / toggleHiddenFiles | `Cmd+R` / `Cmd+.` | ✅ |
| switchPanel | `Tab` | ✅ |
| newTab / openSelectedFolderInNewTab / closeTab | `Cmd+N` *(新增)* / `Cmd+Up` / `Cmd+W` | ✅ |
| switchTabInSamePanel（以及反方向） | `Ctrl+Tab` / `Ctrl+Shift+Tab` | ✅ |
| openCurrentFolderInLeftPanel / …RightPanel | `Cmd+Left` / `Cmd+Right` | ✅ |
| showFavorites（收藏夹菜单：常用目录、用户添加的目录、添加/删除当前目录；用户目录保存在 `favorites.json`） | `Cmd+D` | ✅ |
| enterItem（进入包或压缩包内部，TC 的 Ctrl+PgDn） | `Cmd+PageDown` *(新增)* | ✅ |
| openWithDefaultApp（用默认程序打开） | `Shift+Enter` *(新增)* | ✅ |
| focusPathBar *(新增)*（编辑当前目录路径） | `Cmd+L` | ✅ |
| showHistory *(新增)*（路径栏右边的最近目录下拉列表） | `Opt+H` | ✅ |
| copy / move / rename / createDirectory | `F5` / `F6` / `Shift+F6`,`F2` / `F7` | ✅ |
| delete（移到废纸篓） | `F8`, `Delete`, `Backspace`, `Cmd+Backspace` | ✅ |
| deletePermanently（立即删除） | `Shift+F8`, `Shift+Delete`, `Shift+Backspace`, `Cmd+Opt+Backspace` | ✅ |
| previewFile（用系统"预览" App 打开）/ editFile（用默认程序打开） | `F3` / `F4` | ✅ |
| openTerminal（在当前面板的目录打开终端；`terminal:` 可以改用 iTerm 等） | `Cmd+G` | ✅ |
| showInfo（Finder 的"显示简介"窗口；通过 Apple Events 让 Finder 打开，首次使用时系统会询问是否允许控制 Finder） | `Cmd+I` | ✅ |
| showShortcuts（应用菜单 Reload Config 下面的快捷键列表，模态对话框，Esc / Cmd+W 关闭：操作、快捷键、来源（默认或配置文件），点表头排序，配置重新加载后自动更新） | 无 | ✅ |
| openFind（查找文件，见下面"查找"一节） | `Opt+F7` | ✅ |

**快速过滤**：面板有三种模式。
- **浏览模式**：列表有键盘焦点。
- **编辑模式**：目前只有重命名，名称单元格变成输入框。
- **过滤编辑模式**：
  - **进入**：浏览模式下输入一个没有绑定命令的可打印字符（不带 Cmd/Ctrl）时，列表底部出现过滤框，并接收这个字符。输入法（如拼音）也能用。
  - **编辑**：过滤框是普通输入框，每次修改立即过滤列表。上下键和翻页键移动列表光标。
  - **退出**：Enter 或 Esc 回到浏览模式，过滤条件保留，过滤框继续显示。Tab 回到浏览模式后再执行 Tab 的命令（切换面板）。

**清除**：在浏览模式下按 Esc（clearSelection），依次停止正在进行的展开扫描、清除过滤、清除标记。启动时、打开新文件夹时、切换 tab 时，过滤条件都会清除，过滤框隐藏。刷新同一个文件夹时保留过滤。

**匹配规则**：过滤框左边的 `.*` 按钮在两种模式之间切换。模式属于面板，清除过滤后仍然保留。
- **普通模式**（默认）：
  - 按空格把输入拆成几段，名称必须包含所有段，顺序不限。例如 `rep 2024` 能匹配 `2024 Report.pdf`。
  - 不分大小写、重音、全角半角。
- **正则模式**：
  - 输入是正则表达式，在名称中搜索，不分大小写。例如 `\.(jpe?g|png)$`。
  - 表达式还没写完（无法编译）时，文字变红，列表保持上一个有效的结果。
- 树形模式下同样按名字过滤，不匹配的节点被去掉。展开着的文件夹如果里面有匹配的项，即使自己的名字不匹配也保留，这样能看到匹配项所在的路径。折叠的文件夹只看自己的名字。

**标记**：被过滤掉的行保留标记，但文件操作只作用于可见的标记行。

### 1.2 YAML 配置文件

- **【已定 B】位置**：`~/.config/catcommander/config.yaml`，如果设置了 `$XDG_CONFIG_HOME`，就用 `$XDG_CONFIG_HOME/catcommander/config.yaml`。
  - 第一次启动时，如果没有配置文件，就生成一份 `config.example.yaml`，里面列出全部命令和默认键位，作为说明文档。不生成 `config.yaml` 本身，免得以后改默认值时，用户手里的旧副本把新默认值盖住。
  - 应用菜单里有 "Open Config Folder"（在当前面板新开一个标签页显示配置文件夹，光标停在 config.yaml 上；没有 config.yaml 时先建一个带注释的空文件）、"Reload Config" 和 "Keyboard Shortcuts"。About 窗口里有 GitHub 链接。
  - **自动重新加载**：监视配置文件所在的目录，而不只是文件本身，因为 vim 这类编辑器保存时会先写新文件再改名。文件一保存就重新加载；如果格式错误，保留上一次的有效配置。
- 格式（命令名用 camelCase）：

```yaml
shortcuts:
  copy: F5                     # 单个按键
  rename: [Shift+F6, F2]       # 多个备选按键
  openTerminal: []             # 空列表 = 解除绑定
  expandCurrentFolder: Ctrl+B  # 改回 TC 原本的按键
quickAccess:                   # 常用目录栏，见 2.2；不写就用默认列表
  - { name: Projects, path: ~/src }
```

- 合并规则和老项目一样：在配置里写了的命令，**整体替换**它的默认键，没写的保留默认。合并结果只放在内存里，不回写文件。"Restore Default Shortcuts" 的做法是清空 `shortcuts:`。
- 出错的处理：
  - 命令名不认识、按键写法解析不了：跳过这一条，记日志，并在状态栏提示一次。
  - 两个命令绑了同一个键：后写的生效，同时警告。
  - 整个文件格式错误：启动时用默认配置；自动重新加载时保留上一次的有效配置。两种情况都弹出一个不阻塞操作的提示，写明出错的行号。

### 1.3 分发：所有按键只走一条路径

老项目里有 4 条按键路径（Avalonia 路由、SharpHook 钩子、AppKit 菜单的 keyEquivalent、控件自己的处理），这是 README 里很多 bug 的根源。新架构只保留一条：

1. **`CatApplication.sendEvent(_:)`**（NSApplication 子类）在 AppKit 分发之前看到每一个 keyDown 事件。
2. 把事件转成 `KeyChord`，查 keymap 得到 `Command`。如果当前在编辑文字，并且这个键属于文字编辑保留键（方向键、Enter、Esc、Cmd+C/V/X/A/Z 等，沿用老项目的 `TextEditKeyExceptions`），就放行不拦。
3. 按责任链分发：窗口 → 当前面板 → 当前 tab，对应老项目的 `IShortcutCommandSource`。在 Swift 里是一个协议 `CommandHandler { canPerform(_:), perform(_:) }`。
4. **菜单和工具栏只是同一套命令的另一个入口。**
   - 菜单项的快捷键文字由 keymap 生成，不在代码里写死（老项目 Lesson 8）。
   - 菜单项的 action 调同一个 dispatcher。
   - 如果菜单项是被键盘触发的（`NSApp.currentEvent` 是 keyDown），就忽略这次触发，避免和第 2 步重复执行。
   - 用户的键位如果和系统标准菜单项冲突（比如 `Cmd+M` 默认是"最小化"），生成菜单时把系统菜单项的快捷键去掉。

### 1.4 拦截系统快捷键（分两级）

| 级别 | 机制 | 能拦什么 | 代价 |
|---|---|---|---|
| **1：应用内（始终开启）** | 上面的 `sendEvent` 覆写，加上 `NSWindow.allowsAutomaticWindowTabbing = false` | AppKit 和菜单抢走的组合键：`Ctrl+Tab`（窗口标签）、`Cmd+.`（取消）、`Cmd+W`、`Cmd+M` 等。老项目踩过的这些坑都在这一级 | 不需要任何权限 |
| **2：系统级（默认开启）** | `CGEventTap`（session 级，插在队首，可以吞掉事件） | WindowServer 和 Dock 先拿走的键：调度中心的 `Ctrl+方向键`，以及 F3/F4 没有按住 Fn 时的媒体功能等 | 需要"辅助功能"权限 |

第 2 级的规则：
- 只在 CatCommander 是前台应用时启用这个 tap（监听 App 激活和失活来开关），对应老项目的 `ForegroundAppChecker`。
- 只吞掉 keymap 里绑定了的键。
- 回调函数里只做查表和吞事件，真正执行命令时异步派发回主线程（老项目 Lesson：在原生回调里出错会让整个进程崩溃）。
- `Cmd+Tab` 和 `Cmd+Space` 这类键，即使用 event tap 也拦不稳，默认不绑定，并在文档里说明。

**【已定 C】第 2 级默认开启**：
- 第一次启动时，如果还没有"辅助功能"权限，弹出说明并跳转到"系统设置 → 隐私与安全性 → 辅助功能"。
- 用户拒绝或者还没授权时，自动退回只用第 1 级，在状态栏显示一个常驻的小提示，点击它可以重新发起授权。授权后不用重启 App 就生效：轮询 `AXIsProcessTrusted()`，变为已授权后再创建 tap。
- YAML 里可以关掉：

  ```yaml
  shortcuts:
    systemInterception: false   # 默认 true
  ```

- **开发期的注意点**：macOS 记录辅助功能授权时，认的是 App 的代码签名。ad-hoc 签名（`-`）每次重新编译签名都会变，授权就失效了，得重新勾选。解决办法：
  - 用一个固定的 "Apple Development" 证书签名（免费的 Apple ID 就能申请）。签名一直绑定同一个证书，授权就能保留。
  - 打包脚本已经支持 `SIGN_IDENTITY`；开发时我会把 Debug 配置也改成读取一个本地不提交的 `.xcconfig` 里的签名设置。

> 需要实测：F3 这类键在"媒体键模式"下，event tap 能不能收到可以吞掉的 keyDown（有的键盘发的是 keyCode 160 这样的特殊码）。这一点在 M7 先做个小实验再定方案。

### 会话恢复

- 两个面板的 tab 都会保存：目录地址（可以是压缩包里的目录）、是否显示隐藏文件、列表/树形视图，以及每个面板的当前 tab 和当前面板。
- 每次变化后约 1 秒保存一次，退出时再保存一次，所以崩溃或被强制结束也只丢最后一秒。保存在 UserDefaults 的 `WindowSession`。
- 启动时还原。目录已经不存在时，打开最近的上级目录。展开视图（Cmd+B）的 tab 还原成展开前的目录。
- 排序方式、光标位置、历史记录不保存。

### 查找（Opt+F7）

TC 的查找对话框功能很多，这里只做按文件名查找：

- 在当前面板的目录及其所有子目录里找，结果边输入边更新，最多显示 10,000 条。
- 名称模式（默认），类似 `find -iname`：
  - 没有通配符时，只要名字里包含这段文字就算匹配，和 TC 一样（"101" 能找到 "20201012"）。
  - 有 `*`、`?`、`[…]` 时要匹配整个名字（`*.jpg`）。
  - 不区分大小写和重音。
- `.*` 按钮切换到正则模式：在名字里搜索，不区分大小写。正则写错时文字变红。
- 结果按层级排列，浅的在前。隐藏文件也会找；符号链接和 .app 这类包不进入。也能在压缩包里找。
- 上下键在输入框里直接选结果。Enter 或双击：关闭对话框，在新 tab 里打开结果所在的目录，光标停在结果上。Esc：关闭，什么都不做。
- 下次打开时保留上次的文字和模式。

## 2. 双面板布局

```
┌ 窗口：NSToolbar（统一样式，按钮由命令生成，图标用 SF Symbols）──────┐
│ 常用目录栏（整个窗口共用）⌂ 🖥 📄 ⬇ 💽 🌐 …                    │
│ ┌──── 左面板 ────────────────┐┃┌──── 右面板 ────────────────┐ │
│ │ [tab1][tab2][+]            │┃│ …                          │ │
│ │ [📂▾][/Users/cjn/src     ][🕘▾]│┃│                            │ │
│ │ 文件列表（NSOutlineView）   │┃│                            │ │
│ │ 状态栏：已选 2/120 个文件 …  │┃│                            │ │
│ └────────────────────────────┘┃└────────────────────────────┘ │
└──────────────── NSSplitView（分隔条位置自动保存）─────────────┘
```

中间那条竖着的工具栏（TC 的按钮栏）按你的要求省略。

### 2.1 菜单和工具栏

- **菜单**：CatCommander / File / Edit / Mark / View / Go / Panels / Window（没有 Help 菜单）。菜单项从命令表生成，快捷键文字来自 keymap（见 1.3）。
- **工具栏**：
  - 按钮：Copy、Move、Rename、Delete、New Folder、Find、Expand、视图切换（列表/树）、显示隐藏文件。
  - 本轮还没实现的命令显示为不可用。
  - 用户可以自定义工具栏（`NSToolbar` 自带的 `allowsUserCustomization`）。

### 2.2 常用目录栏（对应 TC 的驱动器栏）

- 整个窗口共用一条，在两个面板上方。点击后在当前活动面板中打开。
- 默认显示：Home、Desktop、Documents、Downloads、Applications、`/`、Network，再加上所有已挂载的卷（`FileManager.mountedVolumeURLs`）。
- macOS 没有 Windows 那样的"网上邻居"目录，网络共享（smb、afp、nfs）挂载在 `/Volumes` 下，所以 Network 打开 `/Volumes`。
- 监听 `NSWorkspace` 的挂载和卸载通知，自动刷新这一栏。
- 可以用 YAML 的 `quickAccess:` 覆盖默认列表。Finder 侧边栏的"个人收藏"没有公开 API 可以读，所以不做同步。
- 在状态栏或这一栏的末尾显示当前卷的剩余空间，像 TC 那样。
- `Cmd+D` 弹出收藏夹菜单，可以只用键盘选，分三部分：
  1. 常用目录，和这一栏相同。
  2. 用户添加的目录。保存在配置目录的 `favorites.json`，由程序写入，也可以手工编辑。
  3. "添加/删除当前目录"：把当前面板的目录加入或移出第 2 部分，可以是压缩包里的目录。
- 当前目录在菜单里打勾。

### 2.3 Tab 的实现方式：只存数据，共用一个视图

| | 方案 1：每个 tab 一个视图，切换显示 | **方案 2：只有 tab 列表，共用一个视图（已选）** |
|---|---|---|
| 内存 | 每个 tab 一套表格视图和单元格缓存 | 每个面板只有一个表格 |
| 焦点 | 切 tab 时要在多个隐藏视图之间转移焦点，老项目在这里出过很多问题 | 第一响应者永远是同一个视图 |
| 切换速度 | 立即切换，滚动位置自动保留 | 要重新加载数据。NSOutlineView 只画可见行，几万行也只要几毫秒 |
| 需要额外做的 | 很少 | 每个 tab 自己保存视图状态：滚动位置、光标行、标记集合、排序、树的展开状态 |

老项目最后也是用方案 2 修好了新 tab 的 bug（见 `MainPanelViewModel` 的注释）。

- **【已定 D】采用方案 2。**
- 数据结构：`TabState` 保存一个 tab 的全部状态：listing、位置、前进/后退历史、视图模式、排序、光标、标记集合、滚动位置、树的展开节点、是否显示隐藏文件。`PanelState` 保存 tab 列表和当前 tab。
- Tab 栏是自定义视图：
  - 标签上显示目录名；如果是展开结果，标签上加 "⤓" 前缀。
  - 中键点击或悬停时出现的 × 可以关闭 tab。
  - 每个面板至少保留一个 tab：关闭最后一个 tab 时，不删除它，而是把它重置到 Home（和老项目一样）。

### 2.4 路径栏

- **中间**：可编辑的路径输入框。
  - 支持 `~`，也支持压缩包内路径 `a.zip!/dir/file`。
  - 回车跳转；路径不存在时让输入框抖动，并在状态栏提示。
  - 当前活动面板的路径栏高亮，和老项目一样。
- **左边按钮【已定 E】**：弹出一个 popover，里面放 `NSBrowser`，就是 Finder 分栏视图那样的多列浏览。
  - 打开时从当前路径展开。
  - 可以用键盘操作：方向键移动，Enter 跳转到选中的目录，Esc 关闭。
  - 第一版只浏览本地目录，不进入压缩包。
- **右边按钮**：下拉显示历史路径。
  - 每个 tab 最多保留 50 条，按最近访问排序，去重。规则沿用老项目：只记录真实目录，不记录展开结果。

### 2.5 面板状态栏

- 普通目录：`已选 2 / 120 个文件，3 / 15 个目录，1.2 MB / 340 MB` 加剩余空间。
- 展开结果：`展开结果：N 项（扫描中…）`，按 Esc 可以取消扫描。
- 压缩包：显示压缩包名、格式，以及原始大小和压缩后的大小。

### 2.6 激活和焦点

- `Tab` 切换活动面板，点击某个面板也会激活它。
- 沿用老项目的焦点原则（Lessons 3、4）：
  - "响应焦点变化"只记录哪个面板是活动的，不反过来再去设置焦点。
  - 只有明确的命令（按键、点击）才会主动设置焦点。
- 在 AppKit 里，活动面板的文件列表就是窗口的第一响应者，比 Avalonia 简单得多。

## 3. 数据模型（CatCore）

### 3.1 基础类型（从 libcat 移植）

| 老项目 (C#) | 新项目 (Swift) | 说明 |
|---|---|---|
| `IFileSystemItem` | `struct FileItem` | 名称、扩展名、大小、日期、类型（文件/目录/符号链接/**包**）、隐藏、权限、链接目标 |
| `ResourceRef` / `ContainerRef` | 同名 struct | 用 provider 加 provider 内路径来唯一标识一个资源 |
| `ResourceCapabilities` | `OptionSet` | 按能力判断能做什么，不按 provider 类型判断 |
| `IFileSystemProvider` + 可选接口 | `protocol FileSystemProvider`（async）+ 可选协议 | 本轮只做读：列目录、打开读取、取父目录、判断能否进入 |
| `FileSystemProviderRegistry` / Factory | 同名 | 解析路径，决定用哪个 provider（本地、压缩包……） |
| `IListingSource` / `BrowserContext` / `NavigationPolicy` | 同名 | 决定"一个 tab 里显示什么"，以及按 `Left` 时回到哪里 |

- **【已定 F】包和"可以进入的文件"**：`.app`、`.bundle`、`.pages` 这类包（package）在文件系统里其实是目录。按 TC 的思路统一处理：
  - **显示**：像 Finder 一样当文件显示，用包自己的图标。"大小"列先留空，因为包的大小要递归计算整个目录，以后再考虑在后台计算。
  - **Enter / 双击**：用默认程序打开。比如 `.dmg` 会挂载，`.pkg` 会启动安装程序。
  - **进入内部**：用命令 `enterItem`（显示包内容），默认键位 `Cmd+PageDown`，对应 TC 的 `Ctrl+PgDn`。右键菜单里也有"显示包内容"。进入后就是普通目录浏览，在包的根目录按 `Left` 回到包所在的目录。
  - **压缩包例外**：zip/7z 按 Enter 直接进入，和 TC 的默认行为一样。要用外部程序打开压缩包，用右键菜单里的"用默认程序打开"。
  - **以后可以扩展**：`enterItem` 实际上是在问"有没有哪个 provider 能把这个文件当目录打开"。所以以后加一个 Mach-O 插件，把可执行文件里的 `__TEXT`、`__DATA` 等段显示成虚拟文件，就能实现你说的 TC 进入 exe 看 `.text`/`.data` 的功能，不用改界面代码。
  - 本轮的右键菜单只做最少几项：打开、显示包内容、用默认程序打开、在 Finder 中显示、复制路径。
- 本地 provider 用 `FileManager.contentsOfDirectory(at:includingPropertiesForKeys:)`，一次把需要的属性都预取好，避免再逐个文件调用 `stat`。

### 3.2 普通目录

`DirectoryListingSource`：列出一个目录的内容，可以作为复制/移动的目标。按 `Left` 回到上级目录，并把光标停在刚才所在的那个目录上。

### 3.3 展开（TC 的 Ctrl+B / Ctrl+Shift+B）

- `ExpandedListingSource(roots:)`：
  - `Cmd+B` 以光标所在的目录为根；光标在文件上时，用当前面板的目录。
  - `Cmd+Shift+B` 以标记了的目录为根；没有标记时，用光标所在的目录。
- 结果里只列文件（包括 .app 这类包），不列子目录。
- 每一行都保留自己原本的 provider 和所在目录。所以同一份结果里可以混有本地文件和压缩包里的文件，按 `Left` 会回到当前行所在的目录（沿用老项目）。
- **比老项目改进的地方**：
  - 扫描时一批一批地流式返回结果（`AsyncThrowingStream`），界面边扫边显示，按 Esc 取消。避免在 `~` 这种大目录上一直卡住。
  - 增加一个"相对路径"列，像 TC 的展开视图那样显示每个文件在哪个子目录。
- 展开结果只读：不能作为复制/移动的目标，但里面的项目可以作为复制的来源。

### 3.4 压缩包和插件机制

**插件协议**放在 CatCore 里。插件只需要提供压缩包的"扁平条目列表"和"读取单个条目"：

```swift
protocol ArchiveFormatPlugin {
    var id: String { get }                      // "zip"、"7z"……
    var fileExtensions: [String] { get }        // 根据扩展名初筛
    func canOpen(header: Data) -> Bool          // 再用文件头的特征字节确认
    func open(_ url: URL, password: String?) throws -> ArchiveReader
}
protocol ArchiveReader {
    func entries() throws -> [ArchiveEntry]     // 路径、大小、压缩后大小、时间、是否目录、是否加密
    func openEntry(_ path: String) throws -> InputStream
}
```

- 一个通用的 `ArchiveFileSystemProvider` 把扁平的条目列表组织成目录树，规则沿用老项目：
  - 规范化路径；
  - 拒绝含 `..` 的条目，防止路径穿越；
  - 压缩包里没有显式目录条目时，自动补出中间目录。

  这样插件**不用关心树、导航和展开**。目录浏览、树形视图、Cmd+B 展开对所有格式都直接可用。
- 路径写法沿用老项目：`/path/a.zip!/inner/dir`。在压缩包根目录按 `Left`，回到压缩包所在的本地目录。
- 加密的压缩包：插件抛出"需要密码"的错误 → 界面弹出输入框 → 密码只在本进程内缓存（老项目的 `ProviderAuthentication`），以后再接入钥匙串。
- **内置插件【已定 G：方案 (a)】**：

| 方案 | 内容 | 优点 | 缺点 |
|---|---|---|---|
| **(a) 已选** | `CatArchiveZip`（ZIPFoundation）+ `CatArchive7z`（PLzmaSDK，也能读 tar/xz） | 都是 SPM 包，接入简单；7z 支持 AES 加密；ZIPFoundation 以后还能写 zip | 两个依赖 |
| (b) | 只用 libarchive 一个库 | 一个库覆盖 zip/7z/tar/iso/rar… | 系统自带的 dylib 没有头文件（之前查过），要么自带头文件链接系统库，要么自己编译；而且 libarchive 不支持加密的 7z |

  不常见的格式（rar、iso、cab、xar……）留给插件。libarchive 本身就很适合当第一个"外部插件"的例子。
- **插件的形式【已定 H：只用编译期注册】**：
  - 每个插件是一个独立的 SPM target（可以在本仓库里，也可以是外部的 Swift Package），只依赖 CatCore 里的插件协议。
  - 加一种格式 = 新建一个 target，加上一行注册代码：`registry.register(ZipPlugin())`。
  - 第三方插件通过 Swift Package 依赖接入，然后重新编译 App。对目标用户来说，这是可以接受的门槛。
  - 不做外部命令行适配器，也不做运行时加载 `.bundle`。这样也不用关闭 hardened runtime 的 library validation。
  - 协议设计时注意不要跟"格式"绑死，以后 Mach-O 这类"把文件当目录看"的插件也用同一套协议。可以考虑把名字从 `ArchiveFormatPlugin` 改成更通用的 `ContainerFormatPlugin`，到 M6 时再定。

### 3.5 列表视图和树形视图

- 用同一个 `FileOutlineView`（NSOutlineView 子类）实现两种模式：
  - 列表模式：`outlineTableColumn = nil`，不显示展开三角，效果和普通表格一样。
  - 树形模式：把"名称"列设为 outline 列，子节点在展开时才异步加载（先放一个"加载中…"占位行）。本地目录和压缩包都支持。
  - 先做一个小实验，验证运行时切换 `outlineTableColumn` 时的显示效果。
- 列：名称（带图标）、扩展名、大小、修改日期、权限。展开结果多一个"路径"列。可以点表头排序，拖动调整列宽，列状态按面板保存。
- 标记和光标分开（TC 风格）：
  - 光标就是 outline view 的选中行；
  - 标记集合存在 `TabState` 里，标记的行显示成红色文字；
  - 换了目录就清空标记（沿用老项目的规则）。
- 默认是列表模式，`Cmd+T` 切换。
- 当前是**展开结果**时，切换按钮不可用；在树形模式下执行展开，会自动切回列表模式（老项目也是这样）。
- 图标：`NSWorkspace.icon(forFile:)`，加上按扩展名和类型缓存，在后台加载。压缩包里的条目按 UTType 取通用图标。

## 4. 里程碑（每一步都能编译、运行、给你 review）

| # | 内容 | 验收标准 |
|---|---|---|
| M0 | 工程结构：CatCore 包、测试 target、加入 Yams、日志、配置目录 | `swift test` 和 app 构建都通过 |
| M1 | CatCore 数据模型：FileItem、ResourceRef、本地 provider、registry、目录 listing、展开 listing（流式、可取消） | 单元测试覆盖：列目录、上级目录和光标回位、展开顺序、取消扫描 |
| M2 | 快捷键：Command、KeyChord、默认键位、YAML 合并、`CatApplication.sendEvent` 分发、文字编辑时的放行规则、菜单由命令生成 | 单元测试覆盖解析和合并；手动验证 `Ctrl+Tab`、`Cmd+.` 能拦住 |
| M3 | 窗口布局：工具栏、SplitView、面板骨架、tab 栏、路径栏（输入框、历史、路径选择器）、常用目录栏、状态栏、面板激活 | 截图确认布局；能用键盘切换面板和 tab |
| M4 | 文件列表：列表模式、列、排序、图标、进入/返回、前进/后退历史、标记、切换 tab 时保存和恢复状态 | 能用键盘浏览整个磁盘；切换 tab 后光标和滚动位置不变 |
| M5 | 树形模式 + 展开（Cmd+B、Cmd+Shift+B） | 大目录展开时能边扫边显示，Esc 能取消 |
| M6 | 压缩包：插件协议、通用压缩包 provider、zip 和 7z 插件、密码输入框 | 能进出 zip 和 7z，在树形模式下浏览，在压缩包里执行展开 |
| M7 | 系统级拦截（CGEventTap，默认开启）：授权引导、拒绝后退回第 1 级、只在前台生效、开发用的固定签名 | 实测 F3/F4 和 Ctrl+方向键；重新编译后授权仍然有效 |

M1 和 M2 互不依赖，可以并行开发。M3 以后按顺序做。

## 5. 本轮不做的（留到以后）

~~文件操作（复制/移动/删除/重命名/新建目录）、快速过滤、F3 预览、F4 编辑、打开终端、查找、会话恢复（下次启动时还原 tab）~~（已完成）、SFTP、批量重命名、拖放、剪贴板。命令都会先定义好，菜单里显示为不可用。

## 6. 其他已定事项

- **【已定 I】外观**：macOS 原生外观（系统颜色，自动支持深色模式）。TC 的经典配色以后可以做成主题。
- **【已定 J】YAML 里的命令名**：camelCase（`expandCurrentFolder`）。
- **最低系统版本**：先定 macOS 14；遇到兼容性困难就提到 15 或更高，原因记在开头的"决定一览"表里。
