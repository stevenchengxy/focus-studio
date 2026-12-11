# Focus Studio

Focus Studio 是一个面向各类产品的原生 macOS Demo 录制与编辑器。它保存原始画面、鼠标轨迹和点击坐标，把点击转成可编辑的缩放区块，再用同一条 Core Image 与 AVFoundation 管线预览、导出。接入 Codex 后，AI 助手可以协助录制、分析节奏、剪辑和准备宣传镜头；产品网址和 Finlyze 示例都不是固定模板。

局部强调可从录屏、导入视频或图片中框选一个区域，使用聚光、卡片浮起、倾斜揭示、三维透视卡片、圆形放大镜或动态描边，并压暗或模糊背景。效果绑定源片段，在独立效果轨中调整时间，支持撤销；裁剪后拉长可恢复原来的效果区间。Codex 可通过 `capture_frame(source_frame: true)` 查看原素材，再用 `add_region_effect`、`update_region_effect`、`delete_region_effect` 编辑。选区固定，选区内视频继续播放；透视角度、镜片和描边宽度均可调整。暂不包含自动对象跟踪或定格。

录屏、截图、音频和编辑项目保存在本机。账户与导出额度接口使用账户、项目和任务标识，不上传录屏内容。

新用户可按 [Codex 连接指南](docs/CODEX-SETUP.md) 分别配置应用内助手与外部 MCP 控制；生成视频或图片前按 [AI 模型配置](docs/AI-MODEL-SETUP.md) 设置 Ark、Gemini/Veo 等提供商。录制到剪辑的步骤见 [Demo 工作流](docs/AI-DEMO-WORKFLOW.md)，产品宣传镜头的构思见 [AI Promo Skill](skills/focus-ai-promo/SKILL.md)。

产品网站：[Focus Studio](https://focus-studio.stevenchengxy19.chatgpt.site/) · [账户与社区](https://focus-studio.stevenchengxy19.chatgpt.site/account)。目前录制、剪辑与导出免费开放；本地导出无需登录或联网。可通过 ChatGPT 登录[社区](https://focus-studio.stevenchengxy19.chatgpt.site/community)，选择分享产品 Demo 或 AI 素材，本地项目不会自动上传。六种局部特效与编辑功能的使用说明见 [经典特效与账户导出](docs/CLASSIC-EFFECTS-AND-ACCOUNTS.md)。

## 已实现

### 录制与控制

- 整屏或单窗口录制（ScreenCaptureKit）
- 录制源实时预览（1.2）：显示器和窗口卡片约每秒刷新一次缩略图，当前选中的卡片以 12 fps 实时流预览；区域模式在显示器缩略图上标出已框选的区域。预览只保留在内存中，离开录制页立即释放
- 固定区域录制：选择显示器后拖拽框选，`Esc` 取消、`Return`/双击确认；视频、截图与鼠标坐标共用同一范围
- 点击 **Start recording** 后先显示可取消的 3 秒倒计时，倒计时结束前不会启动录制或计时
- 跨显示器、跨 Space/全屏的悬浮录制控制条，包含计时、截图、完成和取消
- 录制中截图并保存到 `~/Pictures/Focus Studio Screenshots/`
- 系统音频和麦克风开关
- 独立采集鼠标轨迹与点击，不把低分辨率系统光标烘焙进原片
- Chrome、Edge、Brave、Chromium、Firefox、Safari 网页内容预设与可调四边裁剪，可隐藏标签栏、地址栏和书签栏；书签栏可单独关闭以避免裁掉未启用书签栏时的网页顶部，窗口模式不会录入 macOS 菜单栏，原始录制保持不变

### Demo 编辑与导出

- 点击自动缩放、连续点击焦点交接，以及 Cinematic / Focused / Smooth / Gentle / Snappy 五种动画节奏；新项目默认 **Cinematic**：镜头先快速切入、再长时间平缓落定，起止两端速度与加速度均为零
- 每段缩放可独立选镜头动作：**Classic push-in** 保持原效果；**Tilt reveal** 斜向推入后回正；**Slide to focus** 侧移聚焦；**Soft drift** 在停留期间轻微漂移。自动缩放和旧项目默认 Classic；选中时间线的缩放块后，在右侧「镜头动作」切换，仍可单独调整入场、停留和退场时长。Codex 可用 `add_zoom` / `update_zoom` 的 `motion_preset` 设置同一预设。
- 相邻点击 pan 链接（1.2）：上一段缩放结束后 1 秒内（可在 Animation 面板调整为 0–2.5 秒）出现的下一次点击，会让镜头保持放大并平滑移动到新目标，而不是先缩回再放大；目标相距过远时仍会先缩回
- 光标动画（1.5）：渲染的自定义箭头沿 120 Hz 零相位高斯平滑的路径运动（Smooth / Medium / Rapid 对应不同平滑宽度，None 保持原始采样），并在每次点击的时刻精确落在点击位置上；箭头与 I-beam（输入框）之间以 0.14 秒交叉淡入并带轻微缩放，不再一帧切换
- 小手光标与系统光标同步（1.9）：录制时按 15 Hz 读取系统当前光标并与箭头、I-beam、小手做指纹比对（不需要任何额外权限），网页链接/可点击处显示小手、输入框显示 I-beam；辅助功能语义（`AXLink` / `AXURL`）作为后备。渲染新增小手图形（系统光标或高对比度 SF Symbol 版本）
- 在「动画」里可以分别调整镜头的跟随强度和跟随速度。强度默认 60%，设为 0 可锁定构图。速度范围为 0.25×–2×，新项目从 0.75× 开始，旧项目沿用 1×。放大时，光标在中央小幅移动会保持构图，快速靠近边缘时镜头会及时跟上。编辑器预览和导出使用同一条跟随轨迹。
- 每个缩放片段默认继承项目速度。在时间线上选中缩放块后，可以单独调整该段，也可以告诉 Codex「把这段的跟随速度调到 0.5×」。Codex 从 `get_project` 读取 `selected_zoom_id`，再调用 `update_zoom` 设置 `follow_speed` 或用 `inherit_follow_speed: true` 恢复继承。
- 时间线缩放操作（1.9）：Zoom 泳道标签旁的 **+** 在播放头处添加缩放；选中缩放块后按 Delete 删除；右键空白处"在播放头处添加缩放"，右键缩放块"复制缩放 / 移除缩放"
- 手动调节过渡时刻（1.8）：自动匹配的时间可以逐段修改。检查器 Timing 新增 **Zoom in ends / 放大完成于** 与 **Zoom out starts / 缩小开始于** 两个绝对时间字段；时间线上选中的缩放块会显示放大/缩小过渡的阴影区，并提供两个内侧把手直接拖动这两个时刻，块的起止不变，编辑后该段标记为手动，不会被自动规则覆盖
- 焦点转移（1.5）：两个放大区域之间的交接 pan 按距离延长（最多比 Zoom in 多 0.25 秒，且始终在链接重叠期内落定），远距离转移不再甩镜；缩放本身保持原曲线；打字接管的镜头不延长，保证输入框及时回到画面
- 重叠缩放的包络以平滑并集合成，焦点从全景中心按同一曲线缓动进入，消除了交接瞬间与画面边缘约束释放时的速度突变；pan 过程叠加方向性运动模糊
- 新录制持续输入时保持焦点放大，输入结束后按可调等待时间平滑缩回；仅记录活动时间与位置，不保存按键或文字
- 紫色 Zoom 时间线：新增、选择、移动、拉伸、禁用和删除
- Auto / Manual Zoom、焦点、倍率、起止时间、Instant 参数
- 「鼠标」面板可设置 0.5–8 倍大小、外观、平滑程度和闲置隐藏。可编辑文本区域自动记录为 I-beam。
- 点击反馈可选择 Ripple / Halo / Pulse，调整颜色、大小、强度、时长与光标按压回弹；连续点击的动画独立淡出，预览和导出一致
- 画布比例、8 组渐变预设、自定义颜色、18 张内置背景图片、macOS 系统壁纸及自选图片、模糊度、亮度、内边距、圆角和阴影
- 24/30/60 fps 与 1280/1920/2560/3840 宽度导出参数
- 带源音频和产品 Demo 混音的 H.264 MP4 导出
- 项目自动保存与本地项目库
- 返回项目库时安全释放预览，不再因旧编辑器读取空项目而崩溃；按编辑顺序保存，防止旧回调覆盖新项目
- 导入现有 MP4/MOV 并手动添加缩放
- 从 PNG/JPEG 截图直接创建可编辑的 12 秒 Demo，并预置三段镜头移动

### 产品 Demo 音频 finishing

新录制、导入视频和截图 Demo **不会自动添加任何音乐或音效**。只有用户在 Audio 面板点击 **Add music or effects** 并明确选择后，才会启用非破坏式混音；预览与最终导出使用相同的音频配置：

- 单独调整原始录制音量
- 从 8 首内置 BGM 中手动选择，或导入自己的音频文件
- BGM 自动循环或裁切至视频时长，并支持音量、淡入和淡出
- 根据点击事件自动加入克制的确认音效
- 在每段 Zoom 的进入和退出点自动加入柔和的 whoosh
- 从 4 种音效中选择，并可分别开关点击/缩放音效和调整音量

4 首原创 BGM 和 4 种原创音效由 [`scripts/generate-audio-assets.swift`](scripts/generate-audio-assets.swift) 程序化生成；另外收录了作者页面明确标记为 CC0 的 `City Loop`、`Overworld (BGM)`、`Calm Loop` 与 `Loading Screen Loop`。完整作者、来源、许可、SHA-256 与编码信息见 [`Resources/Audio/README.md`](Resources/Audio/README.md)。构建脚本会生成原创资源、验证网络资源哈希并打包完整目录。

## 让 Claude Code / Codex 直接使用 Focus Studio（MCP，1.12）

应用内附带 MCP server `Focus Studio.app/Contents/MacOS/focus-studio-mcp`（stdio，基于官方 MCP Swift SDK 0.12.1）。接入后，在 Claude Code 或 Codex 里一句话即可完成"列出录制源 → 录制 → 加缩放、旁白、配乐 → 导出到当前目录"，例如：

> 录制 Chrome 里 localhost:3000 的窗口 20 秒（我来操作），配上 Calm Loop，导出 1920 宽 60 fps 的 MP4 到 ./demo.mp4

- **前台可见**：所有工具都在 Focus Studio 应用里执行。编辑工具和 `capture_frame`、`export_project` 按 `project_id` 先在编辑器里打开对应项目（开着别的项目会先保存再切换）；`assemble_video`、`list_assets` 的 `project_id` 可选，只用来定位该项目的素材目录，不会打开项目。主窗口顶栏下方显示"Claude Code 正在操作…"，每一步改动都能实时看到，也可以随时接手。录制中或应用正忙时，这些工具返回明确的错误。应用没在运行时，第一次调用会在后台启动它（不抢键盘焦点）；只列出工具不会启动应用。
- **首次连接批准**：新的 AI 工具第一次调用时，应用弹窗显示它自报的名称和实际启动 helper 的程序路径，允许后记住。**设置 › AI 工具** 里有总开关"允许 AI 工具控制 Focus Studio"和已批准列表，可以随时撤销。helper 与应用只通过本机 Unix socket 通信（目录 0700、socket 0600、校验同一用户），不监听网络端口。
- **录制**：`start_recording` 后，每块屏幕底部居中的录制控制条先显示 3 秒倒计时（写明哪个 AI 工具请求录制、录什么、是否录声音，可以取消；没有打开主窗口时也会出现），然后收起为录制条，你随时可以暂停/继续、结束或丢弃；控制条不会录进视频，结束的录制都保存到项目库（丢弃的移到废纸篓），没有静默录制。调用在录制真正开始后就返回，AI 可以用自己的工具操作被录的内容。`duration`（1–600 秒）按实际录下的时间计时：从第一帧算起，暂停的时间不算，录满后自动停止，控制条显示剩余录制时间；`wait_for_recording` 等待录制结束（每次最多 240 秒，没结束就再调用），`stop_recording` 立即停止（暂停中也可以），两者都返回新项目的 `project_id`；`wait_for_recording` 和 `get_status` 会报告录制是否处于暂停（`paused`）；录制已经结束时 `wait_for_recording` 返回 `idle`，`last_recording` 里是上一次录制怎样结束，保存了的话还有 `project_id`。录制沿用 Focus Studio 自己的录屏权限，不需要给终端授权。
- **声音先问你**：AI 要为某次录制打开麦克风或系统音频（`microphone` / `system_audio`），而你在录制器里没有打开它们时，倒计时之前 Focus Studio 会弹窗写明哪个 AI 工具（以及实际启动它的程序）要录哪种声音、录什么，让你选 **仅本次允许**（Allow for this recording）、**无声录制**（Record without sound，只录画面、不录任何声音，录制器里本来打开的声音这次也不录；AI 会在结果里看到）或 **取消录制**（Cancel recording，Esc 同样取消，没有默认按钮）；60 秒没有回答就不录制。询问期间你在录制器里关掉的声音，这次录制也不会录。每次录制都重新询问，不会记住，也不改你的录制设置。不额外加声音的录制直接开始，不会被打断；应用内的 AI 助手由你自己操作，不会询问。
- **麦克风权限先确认**：要录麦克风时（你在上面的询问里允许了，或录制器里本来就开着麦克风），Focus Studio 在倒计时之前先确认 macOS 是否允许它使用麦克风：从没问过时，macOS 的麦克风授权对话框在倒计时之前出现，等你回答后才开始倒计时，不会在录制中弹出；AI 工具的调用最多等 60 秒，没有回答就不录制（对话框可能还开着，之后的回答只由 macOS 记住，不会再开始录制）。如果你在 **系统设置 › 隐私与安全性 › 麦克风** 里关掉了 Focus Studio（或在对话框里选了不允许），AI 工具的这次录制不会开始，调用返回错误（`status` 为 `microphone_unavailable`），AI 可以改用 `microphone: false` 只录画面。你自己点录制和应用内的 AI 助手也在倒计时之前等 macOS 的回答，之后照旧开始录制。
- **路径与保护**：相对路径按 AI 工具当前的工作目录解析。导出默认不覆盖已有文件（`overwrite: true` 才覆盖），也不会写项目自己的 `raw.mp4` 和素材；项目库只由应用写入，外部工具不能直接改 `project.json`。
- **长操作**：导出和拼接发送进度通知。一个调用从到达 Focus Studio 算起约 200 秒后仍在进行时返回 `job_id`，用 `wait_for_job` 继续等；这 200 秒还扣除了 helper 启动应用、建立连接已经用掉的时间，等待批准、排队和等你回答声音询问、macOS 麦克风授权的时间也都算在内，所以新 AI 工具的第一次调用同样会在 Codex 的 300 秒超时之内得到回答。批准面板 2 分钟内没人处理时，这次调用不执行，返回错误提示 AI 请你点允许后再调用一次（面板保持打开，再调用会等同一个面板）；极少数情况下（helper 启动和连接应用用了很久）调用的时间会先用完，这时返回 `waiting_for_approval`，处理方式相同。排队时时间用完（例如另一个 AI 工具的调用一直占着），调用同样不执行，返回 `waiting_for_turn`，AI 再调用一次即可；还在等你回答声音询问或 macOS 的麦克风授权时，调用返回 `job_id`，AI 用 `wait_for_job` 取得录制结果。Codex 0.141.0 起默认 300 秒的工具超时足够，一般不需要改配置；更早的 Codex 默认只等 120 秒，请更新，或在 `~/.codex/config.toml` 的 `[mcp_servers.focus-studio]` 下设置 `tool_timeout_sec = 300`，详见 [安装与首次使用](docs/INSTALL.md) 的常见问题。
- **操作边界**：MCP 可在一次录制中执行有边界的点击、滚动与输入，并能读取时间线、分析节奏、编辑片段和素材；这些动作及结果均由 Focus Studio 执行和记录。Codex 可请求生成旁白，付费调用由用户在客户端确认。图像和视频生成通过应用内助手使用。

当前源码提供 57 个 MCP 工具。已安装版本可通过 `tools/list` 查询自己的工具清单。

| 类别 | 工具 |
| --- | --- |
| 状态与项目 | `get_status`、`list_projects`、`get_project`、`rename_project`、`delete_project`（移到废纸篓） |
| 导入 | `import_video`、`create_screenshot_demo` |
| 录制与操作 | `prepare_demo_page`、`list_recording_sources`、`start_recording`、`capture_recording_frame`、`perform_recording_action`、`perform_recording_text`、`pause_recording`、`resume_recording`、`stop_recording`、`wait_for_recording` |
| 剪辑与素材 | `analyze_demo_pacing`、`create_demo_cut`、`get_timeline`、`resolve_timeline_frame`、`list_media_assets`、`list_global_media_assets`、`import_global_media_asset`、`add_global_media_to_project`、`import_media_asset`、`insert_media_asset`、`split_clip`、`trim_clip`、`delete_clip`、`move_clip`、`set_transition`、`set_clip_audio`、`set_image_duration`、`undo_clip_edit`、`redo_clip_edit` |
| 镜头与外观 | `update_zoom`、`add_zoom`、`remove_zoom`、`add_region_effect`、`update_region_effect`、`delete_region_effect`、`set_zoom_style`、`update_settings`（含导出宽度和帧率）、`set_chapters`、`set_background_image` |
| 声音与旁白 | `list_speech_models`、`generate_voiceover`、`edit_voiceover`、`set_audio_mix`、`set_background_music`、`set_sound_effects` |
| 输出 | `capture_frame`（直接返回图片）、`export_project`、`assemble_video`、`list_assets` |
| 长任务 | `wait_for_job` |

**接入**：打开 Focus Studio → **设置 › AI 工具**（AI tools）→ **接入 AI 工具** 中对 Claude Code 或 Codex 点 **接入**（Connect）。应用调用它们自己的命令注册，不改其他配置。每个客户端下方还有可复制的命令：开头是应用找到的命令行工具的完整路径（例如 ChatGPT.app 内置的 `codex`，它不在 PATH 中），找不到时才写 `claude` / `codex`。也可以手动执行（应用在"应用程序"里时）：

```bash
claude mcp add --scope user focus-studio -- "/Applications/Focus Studio.app/Contents/MacOS/focus-studio-mcp"
codex mcp add focus-studio -- "/Applications/Focus Studio.app/Contents/MacOS/focus-studio-mcp"
```

只有 ChatGPT.app / Codex.app 内置的 `codex` 时，把 `codex` 换成它的完整路径（如 `/Applications/ChatGPT.app/Contents/Resources/codex`；设置页的 **拷贝命令** 已经是这样）。接入后开始新的会话即可。批准、撤销和排错见 [安装与首次使用](docs/INSTALL.md)；给 Claude Code 的使用说明见 [`skills/focus-studio-mcp/SKILL.md`](skills/focus-studio-mcp/SKILL.md)。

已知限制：

- Playwright、Claude in Chrome 这类通过浏览器调试协议（DevTools protocol）产生的点击和输入不是真实的鼠标、键盘事件，Focus Studio 记录不到，也就不会自动缩放；录完后用 `add_zoom` 补上。
- 本地 ad-hoc 签名的包每次重新构建后，macOS 可能要求重新授权录屏。

## 可操控应用的 AI 助手、Codex 大脑与语音

- **助手可以操控 Focus Studio**：独立的 AI 助手窗口跨页面存活。对话可完成录制、剪辑、镜头调整、章节标记、音频与导出；录完也可以分析停顿与节奏，再建议保留或裁掉的部分。编辑器选中单个片段后，可用 **AI 优化此片段** 将准确的片段 ID 送入对话，先准备首末帧及短参考视频，再讨论镜头方案；生成和替换不会因点击该按钮而自动发生。
- **两种大脑**：设置 → AI 模型里选择"默认文本模型"（任意已配置的 API Key 提供商，含 OpenRouter）或 **Codex（ChatGPT 登录）**，后者复用本机 Codex app-server，无需 API Key。工具始终在本地执行，付费生成前必须确认。
- **开箱即用**：启动时若 `~/.config/focus-studio/ark.env` 里有火山方舟密钥而应用尚未配置，会自动导入、测试并选定默认模型；设置页也有"从 ark.env 导入"。
- **语音**：麦克风按钮按下即说话（本地语音识别，跟随界面语言，静音自动停止），可选让助手朗读回复。
- **紧凑聊天界面**：1.7.1 起移除数字人与形象选择，保留 AI 助手和 Demo 导演聊天、语音及计划执行能力，安装包不再包含人物模型。
- **交互动效**：消息弹簧入场、打字指示、工具卡片展开、确认卡片滑入、建议芯片错峰出现、麦克风电平表。

## AI 模型网关与 AI 编辑（1.3）

- **设置 → AI 模型**：为 OpenAI、Anthropic、DeepSeek、GLM（智谱）、Kimi（Moonshot）、OpenRouter、火山方舟或任意 OpenAI 兼容端点填入密钥（保存在 `~/Library/Application Support/FocusStudio/secrets.json`，仅本用户可读，不进入项目或安装包），一键测试并拉取模型列表，选择一个"默认文本模型"。OpenRouter 用一把密钥即可访问多家厂商模型。Codex Director 仍走本机 Codex。
- **章节标记** 可在时间线上添加、移动或命名。AI 助手也可以根据录制的点击、缩放与输入时间为演示划分章节。
- **AI 助手（对话式）**：编辑器顶栏 **AI** 按钮打开面板。助手可准备真实产品画面的参考帧，写分镜与提示词，再用用户所选且已配置的 Seedance 或 Veo 视频模型生成片头、片尾或空景；付费前会展示模型、参数和预估费用。生成结果可在应用内预览，进入通用素材库后由用户明确加入某个项目，再放上时间线。设置方法见 [AI 模型配置](docs/AI-MODEL-SETUP.md)。
- **界面**：说明性文字改为工具提示，保留控件与状态，降低信息密度。

## 界面动效（1.2）

页面切换、录制源卡片选中、项目库卡片悬停、编辑器工具栏高亮与检查器切换、时间线 Zoom 块选中、倒计时数字都使用统一的 `StudioMotion` 动效词汇（0.12–0.28 秒）。系统开启"减弱动态效果"时全部退化为淡入淡出。项目库卡片显示通过正式渲染管线生成的带背景样式的首帧海报。

## AI 视频与生图 Skills（火山引擎）

`skills/` 包含产品宣传镜头的分镜与提示词工作流、Seedance / Seedream 生成、无损 Demo 剪辑和 Focus Studio MCP 操作说明。它们适用于不同产品；真实 UI、数据、Logo 和准确文案应来自产品素材，不应让生成模型凭空重画。AI 片段是可选项，不影响录制与编辑。详见 [`skills/README.md`](skills/README.md)。

## 截图转 Demo

在项目库点击 **Screenshot demo** 或 **Animate screenshot**，选择本机 PNG/JPEG 后，Focus Studio 会：

1. 保留图片完整比例并编码为 H.264 MP4；
2. 创建 12 秒、30 fps 的可编辑项目；
3. 添加三段 Manual Zoom 作为初始镜头；
4. 不自动添加音乐或音效；
5. 进入普通编辑器，由用户继续调整背景、裁剪、镜头、光标、音频与导出参数。

源截图不会被修改或覆盖。

## Codex Director

Codex Director 让用户用聊天描述想要的 Demo，例如：

> 打开产品 Dashboard，等待页面加载，点击 Analytics，向下滚动图表，然后停留在总结卡片。

Focus Studio 会通过本机 [`codex app-server`](https://developers.openai.com/codex/app-server) 请求一个符合 JSON Schema 的结构化录制计划。当前原生 Swift 客户端使用 app-server，是为了获得适合产品内深度集成的对话、结构化输出和事件流；并没有把 TypeScript `@openai/codex-sdk` 嵌入 macOS 可执行文件。需要在 Node.js/CI 中做无界面自动化时，可使用官方 [`Codex SDK`](https://developers.openai.com/codex/sdk)。

### 使用方式

1. 在项目库打开 **Codex Director**，进入 **Connection**，选择或自动查找本机 Codex 可执行文件。
2. 点击 **Save & test connection**，使用 Focus Studio 独立登录或明确选择已有 Codex 登录；连接后选择账户可用模型，再用自然语言说明目标 URL、窗口或截图以及展示步骤。
3. 等待 Codex 生成计划，并在右侧检查目标和每一步动作。
4. 点击 **Run plan** 后，Focus Studio 才会打开目标、开始录制并执行计划。
5. 录制结束后进入编辑器，继续微调 Zoom、背景、音效和导出参数。

支持的捕获模式：

- `url`：打开并录制一个 HTTP/HTTPS 网页；浏览器窗口默认使用内容区域裁剪
- `window`：按应用或窗口标题选择一个现有窗口
- `screenshot`：从本机 PNG/JPEG 创建镜头化 Demo

### 安全边界

- Codex 线程运行在 `read-only` sandbox，且只负责生成计划，不直接操控电脑或开始录制
- 必须先看到并确认计划，Focus Studio 才会执行
- 执行器只接受 `wait`、HTTP/HTTPS `navigate`、归一化坐标 `click` 和有限幅度 `scroll`
- 不支持键盘输入、表单提交、账号修改、购买、下载、Shell 命令或破坏性动作
- 点击和滚动被限制在选中的录制窗口；无效坐标和非 HTTP/HTTPS URL 会被拒绝
- 自动点击和滚动需要单独授予 macOS Accessibility 权限

新用户可在应用里手动选取可执行文件，无需通过终端传递环境变量。自动查找支持 PATH、Codex/ChatGPT 应用内置文件和常用安装目录。路径与模型偏好保存在本机，认证由官方 Codex 处理；账号、API Key 和项目不会包含在分发包里。录制和编辑不依赖 Codex，只有 AI Director 需要单独安装和登录。

## 安装到其他 Mac

首次安装请打开官网下载的 DMG，将 **Focus Studio.app** 拖到旁边的 **应用程序** 文件夹，再从访达的“应用程序”打开。已经安装的用户可在 **Focus Studio → 检查更新** 中下载更新，完成当前工作后点击 **安装并重启**。如果用 DMG 手动升级，可以打开包内的应用，点击 **更新并打开**，保存工作并退出旧版后安装会自动继续。再次打开相同版本的安装包会回到已安装的应用。支持 macOS 15+ 的 Apple 芯片和 Intel Mac。

从 macOS 版 1.14.12 起，打开 **设置 → 安装 → 软件更新**，点击 **下载更新**。验证完成后，结束录制、导出或助手任务，返回项目库，点击 **安装并重启**。1.14.11 及更早版本需要先通过安装包升级一次。

每台机器分别授予录屏权限；需要外部应用点击跟踪时授予输入监控。安装包内的 `INSTALL-FIRST.txt` 提供简短指引，完整步骤（包括接入 Claude Code / Codex）见 [安装与首次使用](docs/INSTALL.md)。标记为 `local` 的包采用本地签名，尚未 Apple 公证；安装引导不改变 Gatekeeper 的检查结果。正式签名、公证命令见 [发布指南](docs/RELEASE.md)。

## 构建与运行

要求：

- macOS 15 或更高版本
- Xcode Command Line Tools / Swift 6.1 或更新版本（1.12 起 MCP Swift SDK 及其依赖的清单要求 Swift 6；已在 Swift 6.1 上构建验证）
- Codex Director 为可选功能；使用时需要本机 Codex CLI 或 ChatGPT macOS 应用内置 Codex

```bash
chmod +x scripts/build-app.sh scripts/test.sh
./scripts/build-app.sh
open "dist/Focus Studio.app"
```

`build-app.sh` 默认构建 arm64 + x86_64 通用应用、打包音频并验证动态依赖、最低系统版本与签名；输出 `dist/Focus Studio.app`。1.12 起同时按架构构建 MCP helper `focus-studio-mcp`，放进 `Contents/MacOS/`：它静态链接官方 MCP Swift SDK（`Package.swift` 精确锁定 0.12.1，版本记录在 `Package.resolved`，首次构建需要联网拉取），仍然只链接系统库；脚本先用独立标识 `com.local.focusstudio.mcp` 给 helper 签名，再签整个应用，并把 SDK 及其依赖的许可证写入 `Contents/Resources/ThirdPartyNotices.txt`。本机快速构建可设置 `FOCUS_STUDIO_ARCHS=native`。如果机器上没有签名证书，脚本使用绑定 `com.local.focusstudio` 的 ad-hoc 签名；重新构建后 macOS 可能再次要求授权。正式发布需要 `FOCUS_STUDIO_SIGNING_IDENTITY`，使用 Developer ID 签名。

```bash
./scripts/package-release.sh
```

该命令构建通用应用并生成 DMG、ZIP、SHA-256 校验文件。只打包应用及静态素材，不复制个人项目或登录凭据。`verify-release.sh` 同时检查 helper：架构与应用一致、只依赖系统库、签名标识、没有 entitlements，并对每个可运行的架构做一次 stdio 冒烟测试（握手、工具目录与 `Tests/MCPTests/v1-tools.txt` 一致）。

## macOS 权限

| 权限 | 何时需要 | 未授权时的影响 |
| --- | --- | --- |
| Screen Recording | 录制画面、枚举屏幕与窗口 | 无法开始录制或选择目标 |
| System Audio | 仅在手动开启 System audio 时；默认关闭 | 视频仍可录制，但不包含应用声音 |
| Input Monitoring | 采集其他应用中的鼠标轨迹与点击 | 视频仍可录制，但自动 Zoom 的点击元数据可能缺失 |
| Microphone | 仅在启用麦克风录音时；第一次录麦克风时 macOS 在倒计时之前询问 | 不会录入旁白；AI 工具要录麦克风时不开始录制并返回错误 |
| Accessibility | 输入时保持缩放、识别输入光标，以及 Codex Director 点击/滚动计划 | 视频仍能录制；外部输入活动、I-beam 检测和自动操作不可用 |

进入录制页和点击 Start 不会主动请求可选权限；唯一的例外是开着麦克风开始录制而 macOS 还没问过麦克风权限时，macOS 的授权对话框在倒计时之前出现（否则它会在录制开始后弹出），回答后照常倒计时。System audio 默认关闭；只有用户手动开启它时，macOS 才可能显示系统音频提示。Input Monitoring 未授权时只显示非阻断警告，不会自动打开系统设置。

首次授权 Screen Recording、Input Monitoring 或 Accessibility 后，macOS 可能要求重启应用。请完全退出 Focus Studio，再重新打开 `dist/Focus Studio.app`。如果 Screen Recording 已显示开启但应用仍提示无权限，可将对应开关关闭再打开一次，然后重启应用。

## 测试

```bash
./scripts/test.sh
```

测试会：

- 构建所有 Swift targets；
- 运行权限状态分类测试；
- 检查时间线、动画、六种浏览器内容裁剪、区域坐标换算与旧项目兼容性；
- 生成一段确定性合成网格视频、点击事件和对应自动 Zoom；
- 通过正式渲染管线验证预览/导出一致性；
- 验证源音频、循环 BGM、淡入淡出、点击音效和 Zoom 音效可进入最终 MP4；
- 验证新项目不自动配置 BGM/点击音/Zoom 音，并验证 8 首 BGM、4 种 SFX 的 catalog 完整性；
- 检查输出尺寸、时长、缩放帧差异、裁剪区域与音视频可读性。
- 用隔离的临时项目库反复测试打开、编辑、返回、旧绑定读取与过期回调，验证最新修改落盘。
- 验证 MCP 控制通道（`FocusStudioAppRegression`）：按 `project_id` 编辑、首次连接批准与撤销、调用时间从到达应用算起（等批准或排队超过这段时间时返回 `waiting_for_approval` / `waiting_for_turn`，helper 报告的已用时间限制在 0–600 秒）、socket 权限、录制会话（倒计时、`duration`、`wait_for_recording`、取消、声音询问），以及一次真实链路的端到端调用（`focus-studio-mcp` → 控制服务 → 应用模型，使用临时项目库）；一键接入只针对假的 `claude` / `codex`，不会改动本机配置。
- 运行 `scripts/test-mcp.sh`：工具目录（与 `Tests/MCPTests/v1-tools.txt` 一致）、SDK 适配层、协议版本协商、进度、取消、断线重连；用只依赖标准库的 Python MCP 客户端通过真实 stdio 驱动构建出的 helper，并连接一个假的应用。所有 helper 都设置 `FOCUS_STUDIO_MCP_NO_LAUNCH=1` 和临时 socket，不会打开或连接真实的 Focus Studio。

端到端产物位于 `.artifacts/e2e/`。

## 项目与文件位置

实际项目保存在：

```text
~/Library/Application Support/FocusStudio/Projects/
```

每个项目包含原始 `raw.mp4`、非破坏式 `project.json`，以及项目使用的本地音频副本。所有视觉和音频调整只修改项目元数据或项目资源，原始录制不会被覆盖。

录制中保存的截图位于：

```text
~/Pictures/Focus Studio Screenshots/
```
