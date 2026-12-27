import SwiftUI
import LocalAuthentication
import UIKit

// MARK: - 语言（AppLanguage + L10n 查表）
//
// 覆盖范围（名实边界）：三标签、设置页各项、服务器列表/添加编辑页主要文案、
// 面容锁定页、缓存/字号/语言设置本身。部署页与 AI 聊天页本轮未接入（避免与
// 并行改动冲突），下方 deploy.* / chat.* 词条已备好但尚未接线；其余未覆盖
// 文案保持简体中文。切换即时生效，存 AppStorage("appLanguage")。

enum AppLanguage: String, CaseIterable, Identifiable {
    case zhHans, zhHant, en, ja, ko, de, fr, es
    var id: String { rawValue }

    /// 语言自身名称（不随当前语言变化，方便用户认出自己要选的语言）
    var displayName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .es: return "Español"
        }
    }

    var localeID: String {
        switch self {
        case .zhHans: return "zh-Hans"
        case .zhHant: return "zh-Hant"
        case .en: return "en"
        case .ja: return "ja"
        case .ko: return "ko"
        case .de: return "de"
        case .fr: return "fr"
        case .es: return "es"
        }
    }
}

enum L10n {
    /// 每行 8 列，顺序与 AppLanguage.allCases 一致：
    /// zhHans, zhHant, en, ja, ko, de, fr, es
    private static let table: [String: [String]] = [
        "tab.servers": ["服务器", "伺服器", "Servers", "サーバー", "서버", "Server", "Serveurs", "Servidores"],
        "tab.ai": ["AI 聊天", "AI 聊天", "AI Chat", "AI チャット", "AI 채팅", "AI-Chat", "Chat IA", "Chat IA"],
        "tab.settings": ["设置", "設定", "Settings", "設定", "설정", "Einstellungen", "Réglages", "Ajustes"],
        "tab.expand": ["展开标签栏", "展開標籤欄", "Expand tab bar", "タブバーを展開", "탭 바 펼치기", "Tab-Leiste erweitern", "Développer la barre d’onglets", "Expandir barra de pestañas"],

        "settings.appearance": ["外观", "外觀", "Appearance", "外観", "외관", "Darstellung", "Apparence", "Apariencia"],
        "settings.displayMode": ["显示模式", "顯示模式", "Display mode", "表示モード", "표시 모드", "Anzeigemodus", "Mode d’affichage", "Modo de visualización"],
        "appearance.system": ["跟随系统", "跟隨系統", "System", "システム", "시스템", "System", "Système", "Sistema"],
        "appearance.light": ["日间", "日間", "Light", "ライト", "라이트", "Hell", "Clair", "Claro"],
        "appearance.dark": ["夜间", "夜間", "Dark", "ダーク", "다크", "Dunkel", "Sombre", "Oscuro"],
        "settings.liquidGlass": ["液态玻璃", "液態玻璃", "Liquid Glass", "Liquid Glass", "Liquid Glass", "Liquid Glass", "Liquid Glass", "Liquid Glass"],
        "settings.glassIntensity": ["玻璃强度", "玻璃強度", "Glass intensity", "ガラス強度", "유리 강도", "Glasintensität", "Intensité du verre", "Intensidad del cristal"],
        "settings.ai": ["AI", "AI", "AI", "AI", "AI", "AI", "IA", "IA"],
        "settings.model": ["模型设置", "模型設定", "Model settings", "モデル設定", "모델 설정", "Modelleinstellungen", "Réglages du modèle", "Ajustes del modelo"],
        "settings.chat": ["聊天设置", "聊天設定", "Chat settings", "チャット設定", "채팅 설정", "Chat-Einstellungen", "Réglages du chat", "Ajustes del chat"],
        "settings.skills": ["技能", "技能", "Skills", "スキル", "스킬", "Fähigkeiten", "Compétences", "Habilidades"],
        "settings.memory": ["记忆库", "記憶庫", "Memory", "メモリ", "메모리", "Gedächtnis", "Mémoire", "Memoria"],
        "settings.mcp": ["MCP 服务器", "MCP 伺服器", "MCP servers", "MCP サーバー", "MCP 서버", "MCP-Server", "Serveurs MCP", "Servidores MCP"],

        "settings.statusThresholds": ["状态阈值", "狀態閾值", "Status thresholds", "状態のしきい値", "상태 임계값", "Status-Schwellen", "Seuils d’état", "Umbrales de estado"],
        "thresholds.enable": ["按占用变色", "依用量變色", "Color by usage", "使用率で色分け", "사용량에 따라 색상 변경", "Farbe nach Auslastung", "Colorer selon l’usage", "Colorear según el uso"],
        "thresholds.enableDesc": [
            "开启后，服务器卡和部署页的 CPU、内存、硬盘圆环会按占用变色；关闭后恢复原来的固定颜色。",
            "開啟後，伺服器卡和部署頁的 CPU、記憶體、硬碟圓環會依用量變色；關閉後恢復原本的固定顏色。",
            "When on, the CPU, memory and disk rings on server cards and the Deploy page change color with usage. When off, they keep their fixed colors.",
            "オンにすると、サーバーカードとデプロイ画面の CPU・メモリ・ディスクのリングが使用率で色分けされます。オフでは固定色に戻ります。",
            "켜면 서버 카드와 배포 화면의 CPU·메모리·디스크 링이 사용량에 따라 색이 바뀝니다. 끄면 고정 색상으로 돌아갑니다.",
            "Wenn aktiv, ändern die CPU-, Speicher- und Festplattenringe auf Serverkarten und der Bereitstellungsseite ihre Farbe je nach Auslastung. Wenn aus, behalten sie ihre festen Farben.",
            "Activé, les anneaux CPU, mémoire et disque des cartes serveur et de la page Déploiement changent de couleur selon l’usage. Désactivé, ils gardent leurs couleurs fixes.",
            "Al activarlo, los anillos de CPU, memoria y disco en las tarjetas de servidor y la página de despliegue cambian de color según el uso. Al desactivarlo, mantienen sus colores fijos."
        ],
        "thresholds.desc": [
            "低于黄线是绿色，黄线到红线之间是黄色，达到红线是红色；圆环线条和百分比数字一起变。",
            "低於黃線是綠色，黃線到紅線之間是黃色，達到紅線是紅色；圓環線條和百分比數字一起變。",
            "Below the yellow line is green, between yellow and red is yellow, and at or above red is red. The ring and the percentage number change together.",
            "黄ライン未満は緑、黄から赤の間は黄、赤以上は赤です。リングとパーセント表示が一緒に変わります。",
            "노란 선 미만은 녹색, 노란 선과 빨간 선 사이는 노란색, 빨간 선 이상은 빨간색입니다. 링과 퍼센트 숫자가 함께 바뀝니다.",
            "Unter der gelben Linie grün, zwischen Gelb und Rot gelb, ab Rot rot. Ring und Prozentzahl ändern sich gemeinsam.",
            "Sous le seuil jaune : vert ; entre jaune et rouge : jaune ; au seuil rouge ou au-delà : rouge. L’anneau et le pourcentage changent ensemble.",
            "Por debajo de la línea amarilla es verde, entre amarilla y roja es amarillo y al llegar a la roja es rojo. El anillo y el porcentaje cambian a la vez."
        ],
        "thresholds.yellow": ["黄线", "黃線", "Yellow line", "黄ライン", "노란 선", "Gelbe Linie", "Seuil jaune", "Línea amarilla"],
        "thresholds.red": ["红线", "紅線", "Red line", "赤ライン", "빨간 선", "Rote Linie", "Seuil rouge", "Línea roja"],
        "thresholds.memory": ["内存", "記憶體", "Memory", "メモリ", "메모리", "Speicher", "Mémoire", "Memoria"],
        "thresholds.disk": ["硬盘", "硬碟", "Disk", "ディスク", "디스크", "Festplatte", "Disque", "Disco"],
        "thresholds.cpuDesc": [
            "CPU 占用到黄线变黄提醒，到红线变红警告。",
            "CPU 用量到黃線變黃提醒，到紅線變紅警告。",
            "CPU turns yellow at the yellow line and red at the red line.",
            "CPU が黄ラインで黄、赤ラインで赤になります。",
            "CPU 사용량이 노란 선에 닿으면 노란색, 빨간 선에 닿으면 빨간색으로 바뀝니다.",
            "CPU wird an der gelben Linie gelb und an der roten Linie rot.",
            "Le CPU passe au jaune au seuil jaune et au rouge au seuil rouge.",
            "La CPU se pone amarilla en la línea amarilla y roja en la roja."
        ],
        "thresholds.memoryDesc": [
            "内存占用到黄线变黄提醒，到红线变红警告。",
            "記憶體用量到黃線變黃提醒，到紅線變紅警告。",
            "Memory turns yellow at the yellow line and red at the red line.",
            "メモリが黄ラインで黄、赤ラインで赤になります。",
            "메모리 사용량이 노란 선에 닿으면 노란색, 빨간 선에 닿으면 빨간색으로 바뀝니다.",
            "Speicher wird an der gelben Linie gelb und an der roten Linie rot.",
            "La mémoire passe au jaune au seuil jaune et au rouge au seuil rouge.",
            "La memoria se pone amarilla en la línea amarilla y roja en la roja."
        ],
        "thresholds.diskDesc": [
            "硬盘占用到黄线变黄提醒，到红线变红警告，快满了早点知道。",
            "硬碟用量到黃線變黃提醒，到紅線變紅警告，快滿了早點知道。",
            "Disk turns yellow at the yellow line and red at the red line, so a nearly full disk is spotted early.",
            "ディスクが黄ラインで黄、赤ラインで赤になり、空き不足に早く気づけます。",
            "디스크 사용량이 노란 선에 닿으면 노란색, 빨간 선에 닿으면 빨간색으로 바뀌어 가득 차기 전에 알 수 있습니다.",
            "Festplatte wird an der gelben Linie gelb und an der roten Linie rot, damit eine fast volle Platte früh auffällt.",
            "Le disque passe au jaune au seuil jaune et au rouge au seuil rouge, pour repérer tôt un disque presque plein.",
            "El disco se pone amarillo en la línea amarilla y rojo en la roja, para detectar pronto un disco casi lleno."
        ],
        "thresholds.pushNote": [
            "黄线必须比红线低，拖过头时另一条线会自动让开。",
            "黃線必須比紅線低，拖過頭時另一條線會自動讓開。",
            "The yellow line must stay below the red line; drag past it and the other line moves out of the way.",
            "黄ラインは赤ラインより低く保たれます。行き過ぎるともう一方が自動でずれます。",
            "노란 선은 빨간 선보다 낮아야 하며, 지나치게 끌면 다른 선이 자동으로 비켜납니다.",
            "Die gelbe Linie muss unter der roten bleiben; ziehst du zu weit, weicht die andere Linie automatisch aus.",
            "Le seuil jaune doit rester sous le rouge ; si vous allez trop loin, l’autre seuil se décale automatiquement.",
            "La línea amarilla debe quedar por debajo de la roja; si arrastras de más, la otra línea se aparta sola."
        ],
        "thresholds.normal": ["正常", "正常", "Normal", "正常", "정상", "Normal", "Normal", "Normal"],
        "thresholds.high": ["偏高", "偏高", "High", "高め", "높음", "Hoch", "Élevé", "Alto"],
        "thresholds.critical": ["警告", "警告", "Critical", "警告", "경고", "Kritisch", "Critique", "Crítico"],

        "settings.general": ["通用", "一般", "General", "一般", "일반", "Allgemein", "Général", "General"],
        "settings.language": ["语言", "語言", "Language", "言語", "언어", "Sprache", "Langue", "Idioma"],
        "settings.languageCoverage": [
            "已覆盖：三标签、设置页、服务器页主要文案、锁定页。部署页与 AI 聊天页尚未覆盖，未覆盖文案保持简体中文。",
            "已覆蓋：三標籤、設定頁、伺服器頁主要文案、鎖定頁。部署頁與 AI 聊天頁尚未覆蓋，未覆蓋文案保持簡體中文。",
            "Covered: tabs, Settings, main Servers text, lock screen. Deploy and AI Chat are not covered yet; uncovered text stays in Simplified Chinese.",
            "対応済み：タブ、設定、サーバー画面の主要文言、ロック画面。デプロイと AI チャットは未対応で、未対応文言は簡体字中国語のままです。",
            "지원: 탭, 설정, 서버 화면 주요 문구, 잠금 화면. 배포와 AI 채팅은 아직 지원하지 않으며, 미지원 문구는 간체 중국어로 표시됩니다.",
            "Abgedeckt: Tabs, Einstellungen, Haupttexte der Server-Seite, Sperrbildschirm. Bereitstellung und AI-Chat sind noch nicht abgedeckt; nicht abgedeckte Texte bleiben auf Chinesisch (vereinfacht).",
            "Couvert : onglets, Réglages, textes principaux des Serveurs, écran de verrouillage. Déploiement et Chat IA ne sont pas encore couverts ; les textes non couverts restent en chinois simplifié.",
            "Cubierto: pestañas, Ajustes, textos principales de Servidores, pantalla de bloqueo. Despliegue y Chat IA aún no están cubiertos; el texto no cubierto permanece en chino simplificado."
        ],

        "settings.textSize": ["文字大小", "文字大小", "Text size", "文字サイズ", "글자 크기", "Textgröße", "Taille du texte", "Tamaño del texto"],
        "textSize.small": ["小", "小", "Small", "小", "작게", "Klein", "Petit", "Pequeño"],
        "textSize.standard": ["标准", "標準", "Standard", "標準", "표준", "Standard", "Standard", "Estándar"],
        "textSize.large": ["大", "大", "Large", "大", "크게", "Groß", "Grand", "Grande"],
        "textSize.xlarge": ["特大", "特大", "Extra large", "特大", "아주 크게", "Sehr groß", "Très grand", "Muy grande"],
        "textSize.preview": ["预览：服务器连接正常", "預覽：伺服器連線正常", "Preview: server connected", "プレビュー：サーバー接続正常", "미리보기: 서버 연결 정상", "Vorschau: Server verbunden", "Aperçu : serveur connecté", "Vista previa: servidor conectado"],
        "textSize.note": [
            "对全 App 生效（覆盖系统动态字体档位）。",
            "對全 App 生效（覆蓋系統動態字體檔位）。",
            "Applies app-wide (overrides the system Dynamic Type size).",
            "アプリ全体に適用されます（システムの Dynamic Type を上書き）。",
            "앱 전체에 적용됩니다(시스템 Dynamic Type 크기를 덮어씀).",
            "Gilt für die ganze App (überschreibt die Dynamic-Type-Größe des Systems).",
            "S’applique à toute l’app (remplace la taille Dynamic Type du système).",
            "Se aplica a toda la app (sustituye el tamaño Dynamic Type del sistema)."
        ],

        "settings.faceID": ["面容解锁", "面容解鎖", "Face ID unlock", "Face ID ロック", "Face ID 잠금 해제", "Face ID-Entsperrung", "Déverrouillage Face ID", "Desbloqueo con Face ID"],
        "faceID.desc": [
            "开启后，启动 App 或切到后台超过 30 秒再回来时需验证；验证可用面容或设备密码。",
            "開啟後，啟動 App 或切到背景超過 30 秒再回來時需驗證；驗證可用面容或裝置密碼。",
            "When on, launching the app or returning after 30+ seconds in the background requires Face ID or your device passcode.",
            "オンにすると、アプリ起動時や 30 秒以上バックグラウンドから戻った時に Face ID またはデバイスパスコードが必要です。",
            "켜면 앱 실행 시 또는 백그라운드에서 30초 이상 지난 뒤 돌아올 때 Face ID 또는 기기 암호가 필요합니다.",
            "Wenn aktiv, ist beim App-Start oder nach über 30 Sekunden im Hintergrund Face ID oder der Gerätecode erforderlich.",
            "Activé, le lancement de l’app ou le retour après plus de 30 s en arrière-plan exige Face ID ou le code de l’appareil.",
            "Al activarlo, abrir la app o volver tras más de 30 s en segundo plano requiere Face ID o el código del dispositivo."
        ],
        "faceID.unavailable": ["此设备无法使用面容解锁", "此裝置無法使用面容解鎖", "Face ID is unavailable on this device", "このデバイスでは Face ID を使えません", "이 기기에서는 Face ID를 사용할 수 없습니다", "Face ID ist auf diesem Gerät nicht verfügbar", "Face ID n’est pas disponible sur cet appareil", "Face ID no está disponible en este dispositivo"],
        "faceID.notEnrolled": ["尚未设置面容，请先在系统设置里录入面容", "尚未設定面容，請先在系統設定裡錄入面容", "Face ID is not set up yet; enroll it in system Settings first", "Face ID が未設定です。先にシステム設定で登録してください", "Face ID가 설정되지 않았습니다. 먼저 시스템 설정에서 등록하세요", "Face ID ist noch nicht eingerichtet; bitte zuerst in den Systemeinstellungen einrichten", "Face ID n’est pas encore configuré ; configurez-le d’abord dans les Réglages système", "Face ID aún no está configurado; configúralo primero en Ajustes del sistema"],
        "faceID.noPasscode": ["设备未设置密码，无法开启", "裝置未設定密碼，無法開啟", "No device passcode is set, so this can’t be turned on", "デバイスパスコード未設定のためオンにできません", "기기 암호가 없어 켤 수 없습니다", "Kein Gerätecode gesetzt; kann nicht aktiviert werden", "Aucun code d’appareil ; activation impossible", "No hay código del dispositivo; no se puede activar"],
        "faceID.reasonEnable": ["验证身份以开启面容解锁", "驗證身分以開啟面容解鎖", "Authenticate to turn on Face ID unlock", "Face ID ロックをオンにするには認証してください", "Face ID 잠금을 켜려면 인증하세요", "Authentifizieren, um Face ID-Entsperrung zu aktivieren", "Authentifiez-vous pour activer le déverrouillage Face ID", "Autentícate para activar el desbloqueo con Face ID"],
        "faceID.reasonDisable": ["验证身份以关闭面容解锁", "驗證身分以關閉面容解鎖", "Authenticate to turn off Face ID unlock", "Face ID ロックをオフにするには認証してください", "Face ID 잠금을 끄려면 인증하세요", "Authentifizieren, um Face ID-Entsperrung zu deaktivieren", "Authentifiez-vous pour désactiver le déverrouillage Face ID", "Autentícate para desactivar el desbloqueo con Face ID"],
        "faceID.reasonUnlock": ["验证身份以解锁 ArgoSSH", "驗證身分以解鎖 ArgoSSH", "Authenticate to unlock ArgoSSH", "ArgoSSH のロックを解除するには認証してください", "ArgoSSH 잠금을 해제하려면 인증하세요", "Authentifizieren, um ArgoSSH zu entsperren", "Authentifiez-vous pour déverrouiller ArgoSSH", "Autentícate para desbloquear ArgoSSH"],
        "lock.title": ["ArgoSSH 已锁定", "ArgoSSH 已鎖定", "ArgoSSH is locked", "ArgoSSH はロックされています", "ArgoSSH가 잠겼습니다", "ArgoSSH ist gesperrt", "ArgoSSH est verrouillé", "ArgoSSH está bloqueado"],
        "lock.subtitle": ["用面容或设备密码解锁", "用面容或裝置密碼解鎖", "Unlock with Face ID or your device passcode", "Face ID またはデバイスパスコードで解除", "Face ID 또는 기기 암호로 잠금 해제", "Mit Face ID oder Gerätecode entsperren", "Déverrouillez avec Face ID ou le code de l’appareil", "Desbloquea con Face ID o el código del dispositivo"],
        "lock.unlock": ["解锁", "解鎖", "Unlock", "ロック解除", "잠금 해제", "Entsperren", "Déverrouiller", "Desbloquear"],
        "auth.failed": ["验证失败，请重试", "驗證失敗，請重試", "Authentication failed; try again", "認証に失敗しました。もう一度お試しください", "인증에 실패했습니다. 다시 시도하세요", "Authentifizierung fehlgeschlagen; bitte erneut versuchen", "Échec de l’authentification ; réessayez", "Autenticación fallida; inténtalo de nuevo"],
        "auth.cancelled": ["已取消验证", "已取消驗證", "Authentication cancelled", "認証をキャンセルしました", "인증이 취소되었습니다", "Authentifizierung abgebrochen", "Authentification annulée", "Autenticación cancelada"],
        "auth.lockout": ["面容已锁定，请用设备密码解锁", "面容已鎖定，請用裝置密碼解鎖", "Face ID is locked; unlock with your device passcode", "Face ID がロックされています。デバイスパスコードで解除してください", "Face ID가 잠겼습니다. 기기 암호로 잠금을 해제하세요", "Face ID ist gesperrt; bitte mit Gerätecode entsperren", "Face ID est verrouillé ; déverrouillez avec le code de l’appareil", "Face ID está bloqueado; desbloquea con el código del dispositivo"],

        "settings.storage": ["存储", "儲存空間", "Storage", "ストレージ", "저장 공간", "Speicher", "Stockage", "Almacenamiento"],
        "cache.total": ["缓存占用", "快取佔用", "Cache size", "キャッシュ使用量", "캐시 사용량", "Cache-Größe", "Taille du cache", "Tamaño de la caché"],
        "cache.attachments": ["AI 附件文件", "AI 附件檔案", "AI attachment files", "AI 添付ファイル", "AI 첨부 파일", "AI-Anhangdateien", "Pièces jointes IA", "Archivos adjuntos de IA"],
        "cache.backdrop": ["背景图内存缓存", "背景圖記憶體快取", "Backdrop image memory cache", "背景画像メモリキャッシュ", "배경 이미지 메모리 캐시", "Hintergrundbild-Speicher-Cache", "Cache mémoire de l’image de fond", "Caché en memoria de la imagen de fondo"],
        "cache.url": ["网络缓存（磁盘+内存）", "網路快取（磁碟+記憶體）", "Network cache (disk + memory)", "ネットワークキャッシュ（ディスク+メモリ）", "네트워크 캐시(디스크+메모리)", "Netzwerk-Cache (Festplatte + Speicher)", "Cache réseau (disque + mémoire)", "Caché de red (disco + memoria)"],
        "cache.temp": ["临时目录", "暫存目錄", "Temporary files", "一時ファイル", "임시 파일", "Temporäre Dateien", "Fichiers temporaires", "Archivos temporales"],
        "cache.clear": ["清理缓存", "清理快取", "Clear cache", "キャッシュを削除", "캐시 지우기", "Cache leeren", "Vider le cache", "Borrar caché"],
        "cache.clearing": ["清理中…", "清理中…", "Clearing…", "削除中…", "지우는 중…", "Wird geleert…", "Nettoyage…", "Borrando…"],
        "cache.refresh": ["重新计算", "重新計算", "Recalculate", "再計算", "다시 계산", "Neu berechnen", "Recalculer", "Recalcular"],
        "cache.confirmTitle": ["清理缓存？", "清理快取？", "Clear cache?", "キャッシュを削除しますか？", "캐시를 지울까요?", "Cache leeren?", "Vider le cache ?", "¿Borrar la caché?"],
        "cache.note": [
            "只删 AI 附件文件、背景图内存缓存、网络缓存和临时文件；不删服务器、聊天记录文字、技能、记忆库和任何凭据。附件删掉后，历史消息里的附件将打不开。",
            "只刪 AI 附件檔案、背景圖記憶體快取、網路快取和暫存檔案；不刪伺服器、聊天記錄文字、技能、記憶庫和任何憑據。附件刪掉後，歷史訊息裡的附件將打不開。",
            "Deletes only AI attachment files, the backdrop memory cache, network cache and temporary files. Servers, chat text, skills, memory and credentials are kept. Deleted attachments in old messages will no longer open.",
            "AI 添付ファイル、背景画像メモリキャッシュ、ネットワークキャッシュ、一時ファイルのみ削除します。サーバー、チャット本文、スキル、メモリ、認証情報は保持されます。削除した添付は過去のメッセージで開けなくなります。",
            "AI 첨부 파일, 배경 이미지 메모리 캐시, 네트워크 캐시, 임시 파일만 삭제합니다. 서버, 채팅 텍스트, 스킬, 메모리, 자격 증명은 유지됩니다. 삭제된 첨부는 이전 메시지에서 열리지 않습니다.",
            "Löscht nur AI-Anhangdateien, Hintergrundbild-Speicher-Cache, Netzwerk-Cache und temporäre Dateien. Server, Chattexte, Fähigkeiten, Gedächtnis und Zugangsdaten bleiben. Gelöschte Anhänge lassen sich in alten Nachrichten nicht mehr öffnen.",
            "Supprime uniquement les pièces jointes IA, le cache mémoire du fond, le cache réseau et les fichiers temporaires. Serveurs, textes de chat, compétences, mémoire et identifiants sont conservés. Les pièces jointes supprimées ne s’ouvriront plus dans les anciens messages.",
            "Solo borra archivos adjuntos de IA, la caché en memoria del fondo, la caché de red y archivos temporales. Se conservan servidores, textos de chat, habilidades, memoria y credenciales. Los adjuntos borrados ya no se abrirán en mensajes antiguos."
        ],
        "cache.cleared": ["已释放", "已釋放", "Freed", "解放しました", "확보했습니다", "Freigegeben", "Libéré", "Liberado"],
        "cache.skipped": ["个文件正在使用，未能删除", "個檔案正在使用，未能刪除", "file(s) in use could not be deleted", "個のファイルが使用中のため削除できませんでした", "개 파일이 사용 중이라 삭제하지 못했습니다", "Datei(en) in Verwendung konnten nicht gelöscht werden", "fichier(s) en cours d’utilisation non supprimés", "archivo(s) en uso no se pudieron borrar"],

        "common.cancel": ["取消", "取消", "Cancel", "キャンセル", "취소", "Abbrechen", "Annuler", "Cancelar"],
        "common.delete": ["删除", "刪除", "Delete", "削除", "삭제", "Löschen", "Supprimer", "Eliminar"],
        "common.save": ["保存", "儲存", "Save", "保存", "저장", "Speichern", "Enregistrer", "Guardar"],
        "common.edit": ["编辑", "編輯", "Edit", "編集", "편집", "Bearbeiten", "Modifier", "Editar"],

        "servers.empty": ["还没有服务器", "還沒有伺服器", "No servers yet", "サーバーがまだありません", "아직 서버가 없습니다", "Noch keine Server", "Aucun serveur pour le moment", "Aún no hay servidores"],
        "servers.emptyHint": ["点右上角 + 添加你的 VPS，\n之后选协议一键部署就行。", "點右上角 + 新增你的 VPS，\n之後選協定一鍵部署就行。", "Tap + at the top right to add your VPS,\nthen pick a protocol to deploy.", "右上の + で VPS を追加し、\nプロトコルを選んでデプロイできます。", "오른쪽 위 + 를 눌러 VPS를 추가하고\n프로토콜을 골라 배포하세요.", "Tippe oben rechts auf +, um deinen VPS hinzuzufügen,\ndann Protokoll wählen und bereitstellen.", "Touchez + en haut à droite pour ajouter votre VPS,\npuis choisissez un protocole à déployer.", "Toca + arriba a la derecha para añadir tu VPS\ny luego elige un protocolo para desplegar."],
        "servers.add": ["添加服务器", "新增伺服器", "Add server", "サーバーを追加", "서버 추가", "Server hinzufügen", "Ajouter un serveur", "Añadir servidor"],
        "servers.edit": ["编辑服务器", "編輯伺服器", "Edit server", "サーバーを編集", "서버 편집", "Server bearbeiten", "Modifier le serveur", "Editar servidor"],
        "servers.delete": ["删除服务器", "刪除伺服器", "Delete server", "サーバーを削除", "서버 삭제", "Server löschen", "Supprimer le serveur", "Eliminar servidor"],
        "servers.deleteThis": ["删除这台 VPS", "刪除這台 VPS", "Delete this VPS", "この VPS を削除", "이 VPS 삭제", "Diesen VPS löschen", "Supprimer ce VPS", "Eliminar este VPS"],
        "servers.deleteTitle": ["删除这台 VPS？", "刪除這台 VPS？", "Delete this VPS?", "この VPS を削除しますか？", "이 VPS를 삭제할까요?", "Diesen VPS löschen?", "Supprimer ce VPS ?", "¿Eliminar este VPS?"],
        "servers.deleteMsg": [
            "只删 App 里保存的这台服务器、它的 SSH 密码和部署预设（含固定 Token），不影响 VPS 本身和上面已部署的节点。",
            "只刪 App 裡儲存的這台伺服器、它的 SSH 密碼和部署預設（含固定 Token），不影響 VPS 本身和上面已部署的節點。",
            "Only removes this server, its SSH password and its deploy preset (including any fixed token) from the app. The VPS itself and deployed nodes are unaffected.",
            "アプリに保存されたこのサーバー、SSH パスワード、デプロイプリセット（固定トークンを含む）のみ削除します。VPS 本体とデプロイ済みノードには影響しません。",
            "앱에 저장된 이 서버, SSH 비밀번호, 배포 프리셋(고정 토큰 포함)만 삭제합니다. VPS 자체와 배포된 노드에는 영향이 없습니다.",
            "Entfernt nur diesen Server, sein SSH-Passwort und sein Bereitstellungs-Preset (inkl. festem Token) aus der App. Der VPS selbst und bereitgestellte Knoten bleiben unberührt.",
            "Supprime uniquement ce serveur, son mot de passe SSH et son préréglage de déploiement (jeton fixe inclus) dans l’app. Le VPS et les nœuds déployés ne sont pas affectés.",
            "Solo elimina este servidor, su contraseña SSH y su ajuste de despliegue (incluido el token fijo) de la app. El VPS y los nodos desplegados no se ven afectados."
        ],
        "servers.sort": ["服务器排序", "伺服器排序", "Reorder servers", "サーバー並び替え", "서버 순서 변경", "Server sortieren", "Réordonner les serveurs", "Reordenar servidores"],
        "servers.sortDone": ["完成排序", "完成排序", "Done reordering", "並び替え完了", "순서 변경 완료", "Sortieren fertig", "Réordonnancement terminé", "Reordenación terminada"],
        "servers.moveUp": ["上移", "上移", "Move up", "上へ移動", "위로 이동", "Nach oben", "Monter", "Subir"],
        "servers.moveDown": ["下移", "下移", "Move down", "下へ移動", "아래로 이동", "Nach unten", "Descendre", "Bajar"],
        "server.namePlaceholder": ["名称（随便起，如 韩国机）", "名稱（隨便起，如 韓國機）", "Name (e.g. Korea box)", "名前（例：韓国機）", "이름(예: 한국 서버)", "Name (z. B. Korea-Server)", "Nom (ex. serveur Corée)", "Nombre (p. ej. servidor Corea)"],
        "server.hostPlaceholder": ["主机 IP 或域名", "主機 IP 或網域名稱", "Host IP or domain", "ホスト IP またはドメイン", "호스트 IP 또는 도메인", "Host-IP oder Domain", "IP ou domaine de l’hôte", "IP o dominio del host"],
        "server.sshPort": ["SSH 端口", "SSH 連接埠", "SSH port", "SSH ポート", "SSH 포트", "SSH-Port", "Port SSH", "Puerto SSH"],
        "server.login": ["登录", "登入", "Login", "ログイン", "로그인", "Anmeldung", "Connexion", "Inicio de sesión"],
        "server.loginFooter": [
            "密码只存在手机 Keychain 里，不上传。v1 只支持密码登录，私钥登录后续版本再加。",
            "密碼只存在手機 Keychain 裡，不上傳。v1 只支援密碼登入，私鑰登入後續版本再加。",
            "The password stays in the phone Keychain and is never uploaded. v1 supports password login only; key login comes later.",
            "パスワードは端末の Keychain のみに保存され、アップロードされません。v1 はパスワードログインのみ対応で、鍵ログインは後日追加予定です。",
            "비밀번호는 휴대폰 Keychain에만 저장되며 업로드되지 않습니다. v1은 비밀번호 로그인만 지원하고 키 로그인은 추후 추가됩니다.",
            "Das Passwort bleibt im Keychain des Telefons und wird nie hochgeladen. v1 unterstützt nur Passwort-Login; Schlüssel-Login folgt später.",
            "Le mot de passe reste dans le trousseau du téléphone et n’est jamais envoyé. La v1 ne prend en charge que la connexion par mot de passe ; la clé viendra plus tard.",
            "La contraseña se guarda solo en el llavero del teléfono y nunca se sube. La v1 solo admite inicio con contraseña; la clave llegará después."
        ],
        "server.username": ["用户名", "使用者名稱", "Username", "ユーザー名", "사용자 이름", "Benutzername", "Nom d’utilisateur", "Nombre de usuario"],
        "server.sshPassword": ["SSH 密码", "SSH 密碼", "SSH password", "SSH パスワード", "SSH 비밀번호", "SSH-Passwort", "Mot de passe SSH", "Contraseña SSH"],
        "server.showPassword": ["显示密码", "顯示密碼", "Show password", "パスワードを表示", "비밀번호 표시", "Passwort anzeigen", "Afficher le mot de passe", "Mostrar contraseña"],
        "server.hidePassword": ["隐藏密码", "隱藏密碼", "Hide password", "パスワードを隠す", "비밀번호 숨기기", "Passwort ausblenden", "Masquer le mot de passe", "Ocultar contraseña"],
        "server.portError": ["SSH 端口要填数字，一般是 22。", "SSH 連接埠要填數字，一般是 22。", "SSH port must be a number, usually 22.", "SSH ポートは数字で入力してください（通常 22）。", "SSH 포트는 숫자여야 합니다(보통 22).", "SSH-Port muss eine Zahl sein, meist 22.", "Le port SSH doit être un nombre, en général 22.", "El puerto SSH debe ser un número, normalmente 22."],
        "server.passwordError": ["密码不能为空，这个版本靠密码登录。", "密碼不能為空，這個版本靠密碼登入。", "Password can’t be empty; this version logs in with a password.", "パスワードは必須です。このバージョンはパスワードでログインします。", "비밀번호는 비울 수 없습니다. 이 버전은 비밀번호로 로그인합니다.", "Passwort darf nicht leer sein; diese Version meldet sich per Passwort an.", "Le mot de passe ne peut pas être vide ; cette version se connecte par mot de passe.", "La contraseña no puede estar vacía; esta versión inicia sesión con contraseña."],

        // 以下词条已备好，部署页 / AI 聊天页本轮未接线（见文件头覆盖说明）
        "deploy.deploy": ["一键部署", "一鍵部署", "Deploy", "デプロイ", "배포", "Bereitstellen", "Déployer", "Desplegar"],
        "deploy.viewNodes": ["查看节点", "查看節點", "View nodes", "ノードを表示", "노드 보기", "Knoten anzeigen", "Voir les nœuds", "Ver nodos"],
        "deploy.uninstall": ["卸载", "解除安裝", "Uninstall", "アンインストール", "제거", "Deinstallieren", "Désinstaller", "Desinstalar"],
        "deploy.protocol": ["协议", "協定", "Protocol", "プロトコル", "프로토콜", "Protokoll", "Protocole", "Protocolo"],
        "chat.placeholder": ["输入消息…", "輸入訊息…", "Type a message…", "メッセージを入力…", "메시지를 입력하세요…", "Nachricht eingeben…", "Saisissez un message…", "Escribe un mensaje…"],
        "chat.send": ["发送", "傳送", "Send", "送信", "보내기", "Senden", "Envoyer", "Enviar"],
        "chat.new": ["新聊天", "新聊天", "New chat", "新規チャット", "새 채팅", "Neuer Chat", "Nouveau chat", "Nuevo chat"]
    ]

    static func t(_ key: String, _ language: AppLanguage) -> String {
        guard let row = table[key] else { return key }
        let index = AppLanguage.allCases.firstIndex(of: language) ?? 0
        return index < row.count ? row[index] : (row.first ?? key)
    }
}

// MARK: - 文字大小

enum AppTextSize: String, CaseIterable, Identifiable {
    case small, standard, large, xlarge
    var id: String { rawValue }

    /// 真缩放：经 dynamicTypeSize 环境作用全 App。
    /// 边界：固定档位会覆盖系统动态字体（无障碍特大字号也会被压到所选档）。
    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .small: return .small
        case .standard: return .large
        case .large: return .xLarge
        case .xlarge: return .xxLarge
        }
    }

    func title(_ language: AppLanguage) -> String {
        L10n.t("textSize.\(rawValue)", language)
    }
}

// MARK: - 清理缓存

struct CacheBreakdown {
    var attachments: Int64 = 0
    var backdrop: Int64 = 0
    var urlCache: Int64 = 0
    var temporary: Int64 = 0
    var total: Int64 { attachments + backdrop + urlCache + temporary }
}

struct CacheClearResult {
    var freedBytes: Int64
    var skippedFiles: Int
}

enum CacheManager {
    private static var aiWorkspaceURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIWorkspace", isDirectory: true)
    }

    static func measure() -> CacheBreakdown {
        CacheBreakdown(
            attachments: directorySize(aiWorkspaceURL),
            backdrop: BackdropImageCache.shared.estimatedBytes,
            urlCache: Int64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage),
            temporary: directorySize(FileManager.default.temporaryDirectory)
        )
    }

    /// 真删：AIWorkspace 内容、临时目录内容、URLCache、背景图内存缓存。
    /// 不碰服务器/聊天记录文字/技能/记忆库/UserDefaults/Keychain。
    /// 释放量 = 清理前占用 − 清理后占用（背景图随后重绘会重新生成少量缓存，
    /// 故释放量按清理当刻实测，不承诺长期保持）。
    static func clear() -> CacheClearResult {
        let before = measure()
        var skipped = 0
        skipped += removeContents(of: aiWorkspaceURL)
        skipped += removeContents(of: FileManager.default.temporaryDirectory)
        URLCache.shared.removeAllCachedResponses()
        BackdropImageCache.shared.clear()
        let after = measure()
        return CacheClearResult(freedBytes: max(0, before.total - after.total),
                                skippedFiles: skipped)
    }

    private static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    /// 删目录内容、保留目录本身；删不掉（占用中）计数返回。
    private static func removeContents(of url: URL) -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        else { return 0 }
        var skipped = 0
        for item in items {
            do { try fm.removeItem(at: item) } catch { skipped += 1 }
        }
        return skipped
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - 面容解锁（LocalAuthentication）

enum BiometricAuth {
    /// 开关可用性：无面容硬件 / 未录入 / 未设设备密码时不可开并给出原因键。
    /// 面容被锁定（lockout）时仍可开，验证走设备密码兜底。
    static func availability() -> (available: Bool, reasonKey: String?) {
        let context = LAContext()
        var error: NSError?
        let canEvaluate = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: &error)
        if context.biometryType != .faceID {
            return (false, "faceID.unavailable")
        }
        if !canEvaluate, let code = (error as? LAError)?.code {
            switch code {
            case .biometryNotEnrolled:
                return (false, "faceID.notEnrolled")
            case .passcodeNotSet:
                return (false, "faceID.noPasscode")
            case .biometryLockout:
                return (true, nil) // 可用设备密码兜底
            default:
                return (false, "faceID.unavailable")
            }
        }
        return (true, nil)
    }

    /// deviceOwnerAuthentication：面容失败/锁定后系统自动给设备密码兜底。
    /// 返回 nil 表示成功，否则返回错误文案键。
    static func authenticate(reason: String) async -> String? {
        let context = LAContext()
        context.localizedFallbackTitle = nil // 用系统默认「输入密码」兜底入口
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: reason)
            return ok ? nil : "auth.failed"
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel:
                return "auth.cancelled"
            case .biometryLockout:
                return "auth.lockout"
            case .biometryNotEnrolled:
                return "faceID.notEnrolled"
            case .passcodeNotSet:
                return "faceID.noPasscode"
            case .biometryNotAvailable:
                return "faceID.unavailable"
            default:
                return "auth.failed"
            }
        } catch {
            return "auth.failed"
        }
    }
}

/// 锁定状态机：启动即锁（若开启）；切后台超过 30 秒回前台再锁。
/// 只认 .background 计时——面容/密码弹窗只触发 .inactive，不会误锁死循环。
@MainActor
final class AppLockManager: ObservableObject {
    @Published private(set) var isLocked: Bool
    @Published private(set) var isAuthenticating = false
    @Published var errorKey: String?

    private var backgroundedAt: Date?
    static let relockInterval: TimeInterval = 30

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "faceIDLockEnabled")
    }

    init() {
        isLocked = UserDefaults.standard.bool(forKey: "faceIDLockEnabled")
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            if isEnabled, !isLocked {
                backgroundedAt = Date()
            }
        case .active:
            guard isEnabled, !isLocked, let since = backgroundedAt else { return }
            backgroundedAt = nil
            if Date().timeIntervalSince(since) > Self.relockInterval {
                errorKey = nil
                isLocked = true
            }
        default:
            break // .inactive（弹窗/下拉通知）不计时、不锁定
        }
    }

    func unlock(language: AppLanguage) async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        errorKey = nil
        let failure = await BiometricAuth.authenticate(
            reason: L10n.t("faceID.reasonUnlock", language))
        isAuthenticating = false
        if let failure {
            errorKey = failure
        } else {
            backgroundedAt = nil
            isLocked = false
        }
    }
}

/// 全屏锁定页（ArgoSSHApp 层 overlay，盖住全部内容）。
struct AppLockView: View {
    @ObservedObject var lockManager: AppLockManager
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans

    var body: some View {
        ZStack {
            GlassTheme.barSurface.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "faceid")
                    .font(.system(size: 56))
                    .foregroundStyle(GlassTheme.accent)
                Text(L10n.t("lock.title", language))
                    .font(.title2.bold())
                Text(L10n.t("lock.subtitle", language))
                    .foregroundStyle(GlassTheme.readableSecondary)
                if let errorKey = lockManager.errorKey {
                    Text(L10n.t(errorKey, language))
                        .font(.footnote)
                        .foregroundStyle(GlassTheme.statusRed)
                        .multilineTextAlignment(.center)
                }
                Button {
                    Task { await lockManager.unlock(language: language) }
                } label: {
                    if lockManager.isAuthenticating {
                        ProgressView()
                    } else {
                        Text(L10n.t("lock.unlock", language))
                    }
                }
                .buttonStyle(.glassProminent)
                .tint(GlassTheme.deployPurple)
                .disabled(lockManager.isAuthenticating)
                .padding(.top, 8)
            }
            .padding(24)
        }
        .task {
            // 出现即自动弹一次验证；失败停在锁定页，点按钮重试（密码兜底在系统弹窗内）
            await lockManager.unlock(language: language)
        }
    }
}

/// 切后台/非活跃时的隐私遮罩（防 App 切换器快照泄露），仅面容解锁开启时用。
struct AppPrivacyCover: View {
    var body: some View {
        ZStack {
            GlassTheme.barSurface.ignoresSafeArea()
            Image(systemName: "lock.fill")
                .font(.system(size: 40))
                .foregroundStyle(GlassTheme.accent)
        }
    }
}

// MARK: - 设置页新增分区（通用 + 存储）

struct AppExtrasSettingsSections: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @AppStorage("appTextSize") private var textSize: AppTextSize = .standard
    @AppStorage("faceIDLockEnabled") private var faceIDEnabled = false

    @State private var faceIDBusy = false
    @State private var faceIDMessageKey: String?

    @State private var breakdown: CacheBreakdown?
    @State private var cacheBusy = false
    @State private var showClearConfirm = false
    @State private var clearResult: CacheClearResult?

    var body: some View {
        GlassCard(title: L10n.t("settings.general", language)) {
            HStack {
                Label(L10n.t("settings.language", language), systemImage: "globe")
                Spacer()
                Picker(L10n.t("settings.language", language), selection: $language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            Text(L10n.t("settings.languageCoverage", language))
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)

            GlassDivider()

            VStack(alignment: .leading, spacing: 8) {
                Label(L10n.t("settings.textSize", language), systemImage: "textformat.size")
                Picker(L10n.t("settings.textSize", language), selection: $textSize) {
                    ForEach(AppTextSize.allCases) { size in
                        Text(size.title(language)).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(L10n.t("textSize.preview", language))
                    .font(.body)
                Text(L10n.t("textSize.note", language))
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }

            GlassDivider()

            Toggle(isOn: faceIDBinding) {
                Label(L10n.t("settings.faceID", language), systemImage: "faceid")
            }
            .disabled(faceIDBusy)
            Text(L10n.t("faceID.desc", language))
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)
            if let faceIDMessageKey {
                Text(L10n.t(faceIDMessageKey, language))
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.statusRed)
            }
        }

        GlassCard(title: L10n.t("settings.storage", language)) {
            if let breakdown {
                cacheRow("cache.total", breakdown.total, bold: true)
                cacheRow("cache.attachments", breakdown.attachments)
                cacheRow("cache.backdrop", breakdown.backdrop)
                cacheRow("cache.url", breakdown.urlCache)
                cacheRow("cache.temp", breakdown.temporary)
            } else {
                HStack {
                    Text(L10n.t("cache.total", language))
                    Spacer()
                    ProgressView()
                }
            }
            Text(L10n.t("cache.note", language))
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)
            if let clearResult {
                Text(clearResultText(clearResult))
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.accent)
            }
            HStack {
                Button {
                    Task { await refreshBreakdown() }
                } label: {
                    Label(L10n.t("cache.refresh", language), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.glass)
                .disabled(cacheBusy)
                Spacer()
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label(cacheBusy ? L10n.t("cache.clearing", language)
                                    : L10n.t("cache.clear", language),
                          systemImage: "trash")
                }
                .buttonStyle(.glass)
                .disabled(cacheBusy || breakdown == nil || breakdown?.total == 0)
            }
        }
        .confirmationDialog(
            L10n.t("cache.confirmTitle", language),
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.t("cache.clear", language), role: .destructive) {
                Task { await clearCache() }
            }
            Button(L10n.t("common.cancel", language), role: .cancel) {}
        } message: {
            Text(L10n.t("cache.note", language))
        }
        .task { await refreshBreakdown() }
    }

    // MARK: 面容开关（开/关都要先验证；不可用时不开并提示）

    private var faceIDBinding: Binding<Bool> {
        Binding(
            get: { faceIDEnabled },
            set: { wantOn in
                guard !faceIDBusy, wantOn != faceIDEnabled else { return }
                Task { await setFaceID(wantOn) }
            }
        )
    }

    @MainActor
    private func setFaceID(_ wantOn: Bool) async {
        faceIDMessageKey = nil
        if wantOn {
            let availability = BiometricAuth.availability()
            guard availability.available else {
                faceIDMessageKey = availability.reasonKey ?? "faceID.unavailable"
                return
            }
        }
        faceIDBusy = true
        let failure = await BiometricAuth.authenticate(
            reason: L10n.t(wantOn ? "faceID.reasonEnable" : "faceID.reasonDisable", language))
        faceIDBusy = false
        if let failure {
            faceIDMessageKey = failure
        } else {
            faceIDEnabled = wantOn
        }
    }

    // MARK: 缓存

    private func cacheRow(_ key: String, _ bytes: Int64, bold: Bool = false) -> some View {
        HStack {
            Text(L10n.t(key, language))
                .fontWeight(bold ? .semibold : .regular)
            Spacer()
            Text(CacheManager.format(bytes))
                .foregroundStyle(GlassTheme.readableSecondary)
                .monospacedDigit()
        }
    }

    private func clearResultText(_ result: CacheClearResult) -> String {
        var text = "\(L10n.t("cache.cleared", language)) \(CacheManager.format(result.freedBytes))"
        if result.skippedFiles > 0 {
            text += " · \(result.skippedFiles) \(L10n.t("cache.skipped", language))"
        }
        return text
    }

    @MainActor
    private func refreshBreakdown() async {
        let measured = await Task.detached(priority: .utility) {
            CacheManager.measure()
        }.value
        breakdown = measured
    }

    @MainActor
    private func clearCache() async {
        cacheBusy = true
        clearResult = nil
        let result = await Task.detached(priority: .utility) {
            CacheManager.clear()
        }.value
        clearResult = result
        cacheBusy = false
        await refreshBreakdown()
    }
}
