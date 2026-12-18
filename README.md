# RootHide 后台与内存工具 0.2.1

0.2.x 合并为一个安装包 `com.colorblack.backgroundtoolkit` 和一个“后台与内存工具”设置页，两个运行模块共用 `com.colorblack.backgroundtoolkit` 中的保后台保护名单。包声明与旧版 `com.colorblack.tombstoneguard`、`com.colorblack.memorybalance` 冲突并替换它们。

| 模块 | 包标识 | 注入范围 | 功能 |
| --- | --- | --- | --- |
| 墓碑休眠守护 | `com.colorblack.backgroundtoolkit` | 仅 `com.apple.SpringBoard` | 对墓碑名单中的 App 在明确进入后台后延迟调用 `pid_suspend`，回前台调用 `pid_resume` |
| 运行内存优化 | `com.colorblack.backgroundtoolkit` | UIKit 主 App，运行时再按名单启用 | 后台内存警告、系统内存压力响应、物理内存前后采样 |

## 与 Hello Memory Status 共存

已按用户提供的软件源核对 `cn.zqbb.hello.memorystatus` 3.9.0-9。它会设置 jetsam 优先级、活跃/非活跃内存限制、nice 值和可选的前台角色。本工程不调用 `memorystatus_control` 修改这些参数，也不修改 Hello Memory Status 的任何文件、设置、守护进程或授权逻辑。

两个运行模块默认读取 `/var/mobile/zqbb/cn.zqbb.hello.memorystatus.plist`，自动排除 `applist` 中 `wantsForeground = true` 的条目。若目标 App 沙箱不允许读取该文件，运行内存优化模块会退回保护名单；墓碑模块在 SpringBoard 中读取，不受目标 App 沙箱影响。

如果某个 App 必须持续执行保后台任务，请把它加入两个模块共用的“保后台保护名单”。墓碑模块还会自动排除已启用 Immortalizer 的 `ImmortalForegroundBundleIDs`。其他保后台插件的内部名单格式不统一，不能在没有实际配置证据时假装全部自动识别。

## 墓碑休眠守护

- 默认没有墓碑 App，安装本身不会挂起任何进程。
- 保护名单覆盖墓碑名单；系统 App 默认排除。
- 默认延迟 10 秒，可设 3～60 秒。回调发生时再次检查前后台状态、名单、进程对象、PID 和进程启动时间。
- 正在通过 SpringBoard 媒体控制器播放音频的 App 会跳过。导航、下载、VoIP 和其他后台任务仍需要用户主动加入保护名单。
- 恢复操作使用同一串行队列，避免“回前台”与“正在挂起”竞争导致恢复丢失。
- 挂起前保存 PID 和启动时间。插件重新加载时只恢复身份仍匹配的记录，避免误操作复用 PID 的其他进程。
- 卸载前执行独立恢复工具；设置页也可点“立即恢复所有挂起 App”。
- “尝试系统内存冻结”默认关闭。开启后在挂起成功时尝试 `pid_hibernate`；系统可因权限、冻结资格、内存预算或进程状态拒绝，日志会保留错误码。

墓碑休眠会暂停普通后台代码、网络活动、通知处理和后台任务。它不是“免费保活”：被冻结的 App 仍可能因内存压力被系统回收。关闭墓碑或把 App 加入保护名单会请求恢复；若恢复返回错误，请保留日志并重启对应 App。

## 运行内存优化

- 默认没有优化 App。模块虽然通过 `com.apple.UIKit` 过滤器加载，但未选中的进程只保留轻量偏好观察，不发内存警告。
- 不注入 `.appex` 扩展，默认排除系统 App 和 SpringBoard。
- 进入后台默认 3 秒后调用 UIKit 的 `_performMemoryWarning`，让 App 按自身实现释放可重建缓存。
- 可响应系统 warn/critical 内存压力，但只在选中 App 已处于后台时执行。
- 每个后台周期最多主动警告一次，默认冷却 600 秒。`before_mb`、`after_mb`、`delta_mb` 只是前后采样，不能把全部变化归因于本插件。
- 不杀进程、不清空文件缓存、不改 `NSURLCache`、不改 jetsam 优先级或内存上限。

该模块必须实际进入目标 App 才能工作。若 App 或 RootHide 配置禁止插件注入，内存优化无法绕过这一限制；同一安装包内的墓碑模块仍在 SpringBoard 中运行。

截图中的“运行内存：1.27 GB / 5.94 GB”分别表示当前可用值和设备可管理的总容量。插件不能增加总容量，也不承诺可用值持续上升。iOS 会把暂时空闲的内存用于缓存；内存警告只能请求选中的后台 App 按自身逻辑释放可重建缓存，释放量和持续时间由 App 与系统决定。

## 设置页

统一入口使用 XML PreferenceLoader plist，偏好 bundle 为 `BackgroundToolkitPrefs.bundle`，主控制器为 `BTRootListController`。0.2.1 将入口中的 `bundle` 字段修正为不带扩展名的 `BackgroundToolkitPrefs`，与 Hello Memory Status、Safari Plus 等可用入口一致，并提供 `icon.png`。控制器显式加载 `Root.plist`，页面同时提供墓碑名单、内存优化名单、共用保护名单、策略开关和恢复按钮。

安装后注销一次，并彻底结束“设置”后重新打开。在系统设置中查找“后台与内存工具”。如果仍没有入口，先确认包管理器已安装 `preferenceloader`，并检查 `/var/jb/Library/PreferenceLoader/Preferences/BackgroundToolkit.plist` 与 `/var/jb/Library/PreferenceBundles/BackgroundToolkitPrefs.bundle` 是否存在。旧版两个入口不应继续保留。

## 安装与真机验收

1. 先卸载旧版墓碑休眠守护和运行内存优化两个 deb，再安装 AltList 与合并包。若包管理器已根据 Conflicts/Replaces 自动移除旧包，可直接检查其结果。安装后注销一次，重新打开“设置”和要优化的 App。
2. 第一次只选一个非关键测试 App，不要先选微信、电话、音乐、导航或正在下载的 App。
3. 在墓碑设置中选择测试 App，保持 10 秒延迟。退到后台超过 10 秒，日志应出现 `event=frozen`；切回前台应出现 `event=resume ... result=0`。
4. 若出现 `freeze_failed`、`pid_api_unavailable` 或持续非零 `errno`，不要继续扩大名单。若 App 回前台无响应，立即在设置中点恢复按钮；仍无效时结束该 App 并重新打开。
5. 内存优化测试使用相同页面和相同设备温度，对比关闭/开启时的物理内存采样和回前台耗时。`delta_mb` 为正只表示第二次采样较小，不等于长期流畅度已经提升。
6. 分别测试微信等真正需要的 App 前，确认 Hello Memory Status 的 `wantsForeground` 条目已被自动排除；其他持续后台对象加入保护名单。通知、后台下载、音视频和导航必须单独验证。

日志：

- `/var/mobile/Library/Logs/TombstoneGuard.log`
- `/var/mobile/Library/Logs/MemoryBalance.log`

沙箱拒绝文件写入时，可在设备上查看统一日志：

```sh
log show --last 30m --info --predicate 'subsystem == "com.colorblack.backgroundtoolkit"'
```

## 构建

需要 macOS、Xcode iPhoneOS SDK、Apple clang 和 RootHide 的 Theos：

```sh
git clone --recursive --depth 1 https://github.com/roothide/theos "$HOME/theos"
export THEOS="$HOME/theos"
export THEOS_PACKAGE_SCHEME=roothide
export TARGET_CODESIGN=codesign
export TARGET_CODESIGN_FLAGS='--force --sign -'

make stage FINALPACKAGE=1
make before-package FINALPACKAGE=1
python3 Tools/repackage.py BackgroundToolkit
```

打包脚本检查 arm64、arm64e ABI v2、代码签名块、RootHide `Library` 包根布局、过滤器、包标识和可执行维护脚本，生成 gzip 格式的 Sileo deb 和独立模块 zip。

本版只完成源码与构建/静态验证，未经过用户真机验证前，不宣称已提升流畅度或后台驻留能力。
