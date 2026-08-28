# gemini-live-translate-macos

MeetingTranslator - 一個基於 macOS SwiftUI、原創 ScreenCaptureKit 與 Gemini 3.5 Live (Bi-directional) API 的即時語音會議翻譯、逐字稿與播報工具。

---

## 🔗 參考資源

本專案基於 Google 於 2026 年 6 月 9 日正式發表的全新即時語音翻譯 API 技術開發。詳細資訊可參考以下官方資源：
- **官方發表部落格**：[Fluid, natural voice translation with Gemini 3.5 Live Translate](https://blog.google/innovation-and-ai/models-and-research/gemini-models/gemini-live-3-5-translate/)
- **開發者說明文件**：[使用 Gemini Live API 進行即時翻譯](https://ai.google.dev/gemini-api/docs/live-api/live-translate?hl=zh-tw)
- **即時逐字稿說明文件**：[Live transcription with the Gemini Live API](https://ai.google.dev/gemini-api/docs/live-api/live-transcribe)
- **批次轉錄與語者分離**：[Audio transcription with Gemini 3.5 Transcribe](https://ai.google.dev/gemini-api/docs/transcribe)

---

## ✨ 核心特色

1. **零虛擬音效卡依賴**：完全採用 macOS 原生 **ScreenCaptureKit** 框架，無須下載與設定 BlackHole 或 Loopback 等第三方虛擬音訊驅動，即可單獨、精準且純淨地擷取選定應用程式的聲音。
2. **Gemini 3.5 Live Translate 支援**：整合最新 `gemini-3.5-live-translate-preview` 雙向 WebSocket API，實現超低延遲的語音對話式翻譯（落後說話者僅數秒），且保留說話者原本的節奏與語氣。
3. **繁體中文即時字幕**：透過雙向通道，即時接收 Gemini Live 回傳的語音識別文字與繁中翻譯字幕，並滾動呈現於懸浮視窗中。
4. **雙聲道音訊口譯播報**：接收 API 回傳的 24kHz Mono 16-bit PCM 翻譯語音，藉由 `AVAudioEngine` 即時播報，讓您邊看會議邊聽實時口譯。
5. **純逐字稿模式**：切換到 `gemini-3.5-transcribe-live` 專用轉錄模型後，App 會停用翻譯與語音播報，只輸出高品質原文逐字稿，並支援說話中的 interim 暫定字幕即時刷新。
6. **語者分離逐字稿**：會後可把整場音訊送去 `gemini-3.5-transcribe` 批次轉錄，產出標示 `spk_1` / `spk_2` 的逐字稿，並讓 AI 從對話內容與你的會議筆記反推每個代號對應到誰。
7. **會議記錄自動化**：停止後自動把逐字稿存成 Markdown、呼叫 Gemini 產生 AI 摘要與行動項目，再把摘要、你的會議筆記與逐字稿合併匯出成一頁 HTML。
8. **多聲道安全重採樣**：透過 `AVAudioConverter` 將擷取到的立體聲/多聲道 48kHz 音訊重採樣為符合 API 需求的 16kHz 單聲道 PCM，並採用「雙呼叫 (Double-Call)」動態記憶體分配，避免多聲道資料複製崩潰與靜音的問題。

---

## 📋 準備工作

在開始編譯與執行本專案前，請確認以下事項：

1. **系統需求**：macOS 13.0 Ventura 或以上版本（ScreenCaptureKit 的最低要求）。
2. **開發環境**：Xcode 14 或以上版本，或安裝有 Swift 編譯器的 Mac 終端機環境。
3. **Gemini API 金鑰**：請前往 [Google AI Studio](https://aistudio.google.com/apikey?hl=zh-tw) 取得您的 API 金鑰。請確認您的 API 金鑰已具備存取 Gemini 3.5 Live Translate 預覽模型的權限。
4. **目標測試程式**：準備一個播放有聲內容的應用程式（例如：使用 Chrome 播放 YouTube 影片，或開啟 Zoom、Google Meet 線上會議）。
5. **系統隱私權設定**：
   - 首次錄製時，macOS 系統會要求**「螢幕錄製」權限**。這是 `ScreenCaptureKit` 安全限制的一部分（即使本 App 僅擷取音訊，系統也視為錄製行為）。
   - 請前往 **系統設定 > 隱私權與安全性 > 螢幕錄製**，將本應用程式勾選啟用，隨後重新啟動 App。

---

## 🛠️ 安裝與建置步驟

本專案提供**命令行腳本**與 **Xcode IDE** 兩種編譯安裝方式。

### 方法一：使用命令行腳本（快速推薦 🚀）

如果您習慣在終端機操作，可以直接執行目錄下的 `build_app.sh`，無須手動開啟 Xcode：

```bash
# 1. 複製本專案並進入目錄
git clone https://github.com/<your-username>/gemini-live-translate-macos.git
cd gemini-live-translate-macos

# 2. 賦予建置腳本執行權限
chmod +x build_app.sh

# 3. 執行編譯打包
./build_app.sh

# 4. 編譯成功後會生成 MeetingTranslator.app，直接使用命令或在 Finder 中打開
open MeetingTranslator.app
```

---

### 方法二：使用 Xcode IDE 手動建置

1. 打開 **Xcode**，選擇 **File > New > Project...**
2. 選擇 **macOS** 平台，選擇 **App** 範本，點擊 Next。
3. 設定專案資訊：
   - **Product Name**: `MeetingTranslator`
   - **Interface**: `SwiftUI`
   - **Language**: `Swift`
4. 建立專案後，在 Xcode 左側導航欄刪除自動產生的 `ContentView.swift` 和 `MeetingTranslatorApp.swift`。
5. 將本專案目錄下所有核心 `.swift` 檔案拖曳匯入至 Xcode 專案中（與 `build_app.sh` 的清單相同）：
   `TranslatorApp.swift`、`ContentView.swift`、`AudioCaptureManager.swift`、`AudioPlaybackManager.swift`、
   `GeminiLiveConnection.swift`、`LiveSetupConfig.swift`、`TranscriptFormatter.swift`、`FloatingSubtitleWindow.swift`、
   `GeminiSummaryService.swift`、`MeetingMinutesView.swift`、`MarkdownRenderer.swift`、`MeetingNotesEditor.swift`、
   `NotesPreviewView.swift`

6. **設定最低 macOS 部署版本**：
   - 點擊 Xcode 頂端的 Project 節點。
   - 在 **General** -> **Minimum Deployments** 中，將 **macOS** 改為 **13.0**。
7. **配置 Sandbox 權限與連線權能 (Capabilities)**：
   - 選擇 **Signing & Capabilities** 標籤頁。
   - 在 **App Sandbox** 設定區塊下，請務必勾選以下兩項，否則連線或音訊會被沙盒阻擋：
     - **Outgoing Connections (Client)**：允許 WebSocket 對外連線至 Google 伺服器。
     - **Audio Input**：在部分系統安全規則下，擷取應用程式音訊需要獲得麥克風/音訊輸入權限。
8. 點擊 Xcode 左上角的 **Play 按鈕 (Cmd + R)** 編譯並測試。

---

## 💡 使用說明

1. 啟動 `MeetingTranslator` 應用程式。
2. 於輸入框中貼上您的 **Gemini API Key**。
3. 開啟您要翻譯的網頁或播放音訊的應用程式（例如播放英文影片的 Google Chrome）。
4. 在 App 中點擊「**重新整理**」按鈕，此時下拉選單會載入系統中所有正在運行的 App。
5. 選擇該應用程式（例如：`Google Chrome` 或 `Zoom`）。
6. 點擊「**開始翻譯**」：
   - 第一次執行時，系統會要求「螢幕錄製」隱私權限，請按照指示前往系統設定勾選後重啟 App。
7. 如果要聽到翻譯出來的繁體中文配音，請開啟「**啟用翻譯音訊播放**」開關。
8. 當該 App 有人說話或發出聲音時，App 視窗底部將會即時流暢地顯示繁體中文翻譯字幕，且音訊會同步同步播報！
9. 停止後，逐字稿會存成 `~/Desktop/meeting-<時間>.md`，並自動產生 AI 會議摘要與合併的會議記錄網頁。

### 只要逐字稿、不要翻譯

在模型欄位下方點擊「**3.5-Transcribe-Live**」快捷鈕（或自行輸入 `gemini-3.5-transcribe-live`），App 會自動切換成純逐字稿模式：

- 只輸出原文文字，不翻譯也不播放語音，雙語與語音兩個開關會自動停用。
- 說話當下會以灰色斜體顯示 interim 暫定字幕，句子定稿後才落進逐字稿。
- 採用 `SMART` 轉錄模式，會自動去掉 uh / um 這類填充詞並補上格式；語言留空自動偵測。
- 停止後的匯出與 AI 摘要流程完全相同，摘要會直接拿原文逐字稿去生成，輸出仍是繁體中文。

> ⚠️ `gemini-3.5-transcribe-live` 單次 session 上限 10 分鐘。App 會在收到 `goAway` 時自動重連續接，但重連瞬間可能會漏掉半句。

### 會後產生語者分離逐字稿

勾選「**會後產生語者分離逐字稿 👥**」（預設關閉，因為會額外花費與時間）。停止後 App 會照常立刻產出 md、AI 摘要與網頁，接著在背景把整場錄音送去批次轉錄，完成後補上 `meeting-<時間>-diarized.md` 並重新產出同一份網頁。

流程與行為：

- 只有勾選時才會把音訊同步錄成 WAV（16kHz 單聲道，約 115MB / 小時），存在系統暫存區，**轉錄成功後自動刪除**；失敗則保留讓你重試。
- 音訊會先上傳到 Files API，用完立刻刪除雲端副本，不留著等 48 小時自動過期。
- 超過 30 分鐘會自動平均切段（API 開語者分離時的上限），匯出時標明段落分界。
- 拿到語者標籤後會用它重跑一次會議記錄，讓待辦事項的「負責人」欄位真的有東西可寫。

> ⚠️ 語者姓名是**推斷**來的。只有逐字稿或筆記中出現明確稱呼、點名或自我介紹時才會填入，並在會議記錄的「與會者」區塊附上判斷依據；沒有線索就維持 `spk_2` 代號，不會臆測。另外官方文件註明最多 8 位講者，且 3 人以上的歸屬屬於實驗性質——多人會議請當參考而非事實。

---

## 🧪 執行測試

本專案沒有使用 SwiftPM／XCTest，測試是把純函式模組與斷言 runner 一起用 `swiftc` 編成執行檔來跑：

```bash
./run_tests.sh
```

涵蓋 `LiveSetupConfig`（三種模式的 setup JSON 欄位）、`LiveResponseParser`（interim／final 逐字稿、翻譯字幕、PCM 音訊、GoAway 事件）、`TranscriptFormatter`（有無中譯兩種匯出格式、摘要輸入、浮動字幕顯示內容、語者逐字稿格式）、`WAVRecorder`（WAV 檔頭位元組）、`AudioChunker`（30 分鐘切段計算）、`GeminiTranscribeService`（語者分組與中英文字詞相接）以及 `GeminiSummaryService`（摘要 prompt 與 schema 組裝、與會者區塊）。修改這些純函式後請先跑過測試再打包。

上傳與批次轉錄本身沒有自動化測試——那需要真的呼叫 API，請以實際會議手動驗證。

---

## 🛠️ 開發細節與踩坑提示

本專案包含了許多在對接 Gemini Live 雙向 WebSockets API 及 macOS Core Audio 時的實戰排雷：

* **模型名稱限制**：Gemini Live WebSocket 雙向端點（`wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`）**不支援** `gemini-3.5-flash`。必須指定 `gemini-3.5-live-translate-preview`、`gemini-3.5-transcribe-live` 或是 `gemini-2.0-flash-exp` 才能完成連線協定握手（否則會報 `CloseCode 1008`）。
* **JSON Payload 位置陷阱**：在 `v1beta` 的 WebSocket Payload 中，`inputAudioTranscription` 和 `outputAudioTranscription` 控制參數應放在 `setup` 根目錄，而非包在 `generationConfig` 內部，否則會回報 `CloseCode 1007` (Invalid JSON payload... Unknown name at 'setup.generation_config')。
* **逐字稿模型的欄位差異**：`gemini-3.5-transcribe-live` 必須把 `responseModalities` 設成 `["TEXT"]`，轉錄參數（`languageCodes`、`mode`、`customVocabulary`）放在 `setup.inputAudioTranscription` 之下，另外由 `setup.realtimeInputConfig.automaticActivityDetection` 控制 VAD。這個模型不會回傳 `outputAudioTranscription`，也不要向它要求 AUDIO 模態。
* **逐字稿模式的重覆字陷阱**：轉錄模型除了 `inputTranscription` 之外，`modelTurn` 的 parts 也可能帶同一段文字。若兩邊都收，同一句話會在字幕與匯出檔中出現兩次，因此本專案在逐字稿模式下只採用 `inputTranscription`。
* **批次轉錄走的是不同 API**：`gemini-3.5-transcribe` 用的是 Interactions API（`POST /v1beta/interactions`），body 形狀與我們產生會議摘要用的 `generateContent` 完全不同，語者分離設定在 `generation_config.transcription_config.mode`，且只能搭配 `verbatim`——不能同時享受 `smart` 模式去贅詞的好處。
* **少了 `timestamp_granularities` 就拿不到語者代號**：語者資訊是掛在 `word_info` 標註上的，而字詞層級標註要在 `mode` 裡明確要求 `"timestamp_granularities": ["word"]` 才會回傳。官方文件的簡短範例沒有這個欄位，照著寫的話 API 會正常回傳逐字稿、不報任何錯，但整份回應完全沒有 annotations，語者分離等於沒開。
* **語者代號的實際格式是 `spk:0`**：文件寫的是 `spk_1`、`spk_2`，實測回傳的是 `spk:0`、`spk:1`（冒號、從 0 開始）。因此本專案不解析代號裡的數字，改用語者在該段落中第一次出現的順序來編號顯示。
* **REST 端點只吃 snake_case**：`generationConfig` 會被回 `Unknown parameter 'generationConfig'. Did you mean 'generation_config'?`。好消息是它會明確報錯，不會默默忽略。
* **語者代號不跨段互通**：切段轉錄時，第 2 段的 `spk_1` 不保證是第 1 段的 `spk_1`。本專案在切過段時會把段號併進代號（`第2段-spk_1`），讓匯出與 AI 姓名推斷共用同一套代號詞彙，避免把兩個人當成同一人。
* **多聲道 AudioBufferList 記憶體安全**：ScreenCaptureKit 傳回的音訊格式可能是立體聲或多聲道。如果以靜態大小分配 `AudioBufferList`，複製時會造成記憶體不足而截斷成全為 0 的空值（造成 Gemini 沒回應，且日誌印出 `是否為靜音(全0): true`）。本專案實作了**雙呼叫 (Double-Call) 技巧**：先傳入 `nil` 獲取所需 size，再動態分配記憶體與 `memcpy` 拷貝，確保多聲道音訊完整複製並成功降頻轉換。

---

## 📝 授權條款

本專案採用 **MIT** 授權條款。
