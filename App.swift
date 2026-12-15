import SwiftUI
import Foundation
import AVFoundation
import Speech
import Combine

// MARK: - SPEECH MANAGER (Giọng cao, sáng + Nhận diện giọng nói ko-KR)
class SpeechManager: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()

    @Published var isSpeaking = false
    @Published var isRecording = false
    @Published var recognizedText = ""
    @Published var voicePitch: Float = 1.28
    @Published var voiceRate: Float = 0.48
    @Published var selectedVoiceID: String = ""
    @Published var availableKoreanVoices: [AVSpeechSynthesisVoice] = []

    override init() {
        super.init()
        synthesizer.delegate = self
        loadKoreanVoices()
    }

    func loadKoreanVoices() {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.starts(with: "ko") }
        self.availableKoreanVoices = voices
        if let preferred = voices.first(where: { $0.name.contains("Yuna") || $0.name.contains("Sora") || $0.quality == .enhanced }) ?? voices.first {
            self.selectedVoiceID = preferred.identifier
        }
    }

    func speak(_ text: String, slow: Bool = false) {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.duckOthers])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("AudioSession error: \(error)")
        }

        let utterance = AVSpeechUtterance(string: text)
        if let voice = AVSpeechSynthesisVoice(identifier: selectedVoiceID) ?? AVSpeechSynthesisVoice(language: "ko-KR") {
            utterance.voice = voice
        }
        utterance.pitchMultiplier = voicePitch
        utterance.rate = slow ? 0.35 : voiceRate
        utterance.volume = 1.0

        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            self.isSpeaking = false
        }
    }

    func requestPermissions(completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            AVAudioSession.sharedInstance().requestRecordPermission { micGranted in
                DispatchQueue.main.async {
                    completion(status == .authorized && micGranted)
                }
            }
        }
    }

    func startRecording() {
        if audioEngine.isRunning {
            stopRecording()
            return
        }
        recognizedText = ""
        recognitionTask?.cancel()
        recognitionTask = nil

        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            return
        }

        recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        guard let recognitionRequest = recognitionRequest else { return }
        recognitionRequest.shouldReportPartialResults = true

        let inputNode = audioEngine.inputNode
        recognitionTask = speechRecognizer?.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            guard let self = self else { return }
            if let result = result {
                DispatchQueue.main.async {
                    self.recognizedText = result.bestTranscription.formattedString
                }
            }
            if error != nil || (result?.isFinal ?? false) {
                self.stopRecording()
            }
        }

        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
            self.recognitionRequest?.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isRecording = true
        } catch {
            isRecording = false
        }
    }

    func stopRecording() {
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        isRecording = false
    }
}

// MARK: - GEMINI AI SERVICE
class GeminiService: ObservableObject {
    @Published var apiKey: String {
        didSet {
            UserDefaults.standard.set(apiKey, forKey: "gemini_api_key")
        }
    }

    init() {
        self.apiKey = UserDefaults.standard.string(forKey: "gemini_api_key") ?? ""
    }

    func generateResponse(prompt: String) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return "⚠️ Bạn chưa nhập Gemini API Key trong tab Giọng đọc & AI. Vui lòng dán API Key miễn phí từ Google AI Studio để kích hoạt AI chấm bài và gia sư!"
        }

        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=\(trimmedKey)"
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt]
                    ]
                ]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: request)
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let candidates = json["candidates"] as? [[String: Any]],
           let first = candidates.first,
           let content = first["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]],
           let text = parts.first?["text"] as? String {
            return text
        } else if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let error = json["error"] as? [String: Any],
                  let message = error["message"] as? String {
            return "❌ Lỗi từ Gemini API: \(message)"
        }
        return "❌ Không nhận được phản hồi hợp lệ từ AI."
    }
}

// MARK: - DATA MODELS & GIÁO TRÌNH TIẾNG HÀN TỔNG HỢP
struct LessonItem: Identifiable, Hashable {
    let id = UUID()
    let level: String
    let unitNumber: Int
    let title: String
    let koreanTitle: String
    let objective: String
    let dialogue: [DialogueLine]
    let keyVocab: [VocabWord]
    let grammarPoints: [GrammarPoint]
}

struct DialogueLine: Identifiable, Hashable {
    let id = UUID()
    let speaker: String
    let korean: String
    let romanization: String
    let vietnamese: String
}

struct VocabWord: Identifiable, Hashable {
    let id = UUID()
    let category: String
    let korean: String
    let hanViet: String
    let vietnamese: String
    let exampleKo: String
    let exampleVi: String
}

struct GrammarExample: Identifiable, Hashable {
    let id = UUID()
    let ko: String
    let vi: String
}

struct GrammarPoint: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let level: String
    let explanation: String
    let formula: String
    let examples: [GrammarExample]
}

struct ChatMessage: Identifiable {
    let id = UUID()
    let isUser: Bool
    let text: String
    let timestamp = Date()
}

struct CurriculumData {
    static let lessons: [LessonItem] = [
        LessonItem(
            level: "Sơ cấp 1",
            unitNumber: 1,
            title: "Bài 1: Giới thiệu bản thân",
            koreanTitle: "제1과: 자기소개",
            objective: "Chào hỏi, giới thiệu tên, quốc tịch, nghề nghiệp theo Giáo trình Tiếng Hàn Tổng Hợp 1.",
            dialogue: [
                DialogueLine(speaker: "Minh", korean: "안녕하세요? 저는 민이라고 합니다.", romanization: "Annyeonghaseyo? Jeoneun Min-irago hamnida.", vietnamese: "Xin chào? Tôi tên là Minh."),
                DialogueLine(speaker: "Jisoo", korean: "안녕하세요? 저는 지수예요. 베트남 사람이에요?", romanization: "Annyeonghaseyo? Jeoneun Jisuyeyo. Beteunam saramieyo?", vietnamese: "Xin chào? Tôi là Jisoo. Bạn là người Việt Nam phải không?"),
                DialogueLine(speaker: "Minh", korean: "네, 베트남 사람이에요. 대학생이에요.", romanization: "Ne, Beteunam saramieyo. Daehaksaengieyo.", vietnamese: "Vâng, tôi là người Việt Nam. Tôi là sinh viên đại học.")
            ],
            keyVocab: [
                VocabWord(category: "Trường học", korean: "학생", hanViet: "Học sinh", vietnamese: "Học sinh, sinh viên", exampleKo: "저는 고등학생이에요.", exampleVi: "Tôi là học sinh cấp 3."),
                VocabWord(category: "Trường học", korean: "선생님", hanViet: "Tiên sinh", vietnamese: "Giáo viên", exampleKo: "한국어 선생님이 친절해요.", exampleVi: "Giáo viên tiếng Hàn rất thân thiện."),
                VocabWord(category: "Gia đình", korean: "사람", hanViet: "Nhân", vietnamese: "Người", exampleKo: "베트남 사람입니다.", exampleVi: "Tôi là người Việt Nam.")
            ],
            grammarPoints: [
                GrammarPoint(
                    title: "N + 이에요 / 예요 (Là...)",
                    level: "Sơ cấp 1",
                    explanation: "Đuôi câu trần thuật/nghi vấn lịch sự thân mật. Danh từ có patchim + 이에요, không patchim + 예요.",
                    formula: "Danh từ (có patchim) + 이에요 | Danh từ (không patchim) + 예요",
                    examples: [
                        GrammarExample(ko: "저는 학생이에요.", vi: "Tôi là học sinh."),
                        GrammarExample(ko: "이것은 사과예요.", vi: "Cái này là quả táo.")
                    ]
                )
            ]
        ),
        LessonItem(
            level: "Sơ cấp 1",
            unitNumber: 2,
            title: "Bài 2: Trường học & Đồ vật",
            koreanTitle: "제2과: 학교와 물건",
            objective: "Hỏi đáp vị trí đồ vật trong lớp học và sử dụng đại từ chỉ định.",
            dialogue: [
                DialogueLine(speaker: "Lan", korean: "여기가 어디예요?", romanization: "Yeogiga eodiyeyo?", vietnamese: "Đây là đâu vậy?"),
                DialogueLine(speaker: "Minjun", korean: "여기는 도서관이에요. 책이 아주 많아요.", romanization: "Yeogineun doseogwanieyo. Chaegi aju manayo.", vietnamese: "Đây là thư viện. Có rất nhiều sách."),
                DialogueLine(speaker: "Lan", korean: "저것은 한국어 사전이에요?", romanization: "Jeogeoseun hangugeo sajeonieyo?", vietnamese: "Cái kia là từ điển tiếng Hàn phải không?")
            ],
            keyVocab: [
                VocabWord(category: "Trường học", korean: "도서관", hanViet: "Đồ thư quán", vietnamese: "Thư viện", exampleKo: "도서관에서 공부해요.", exampleVi: "Tôi học bài ở thư viện."),
                VocabWord(category: "Trường học", korean: "사전", hanViet: "Từ điển", vietnamese: "Từ điển", exampleKo: "한국어 사전이 있어요.", exampleVi: "Tôi có từ điển tiếng Hàn.")
            ],
            grammarPoints: [
                GrammarPoint(
                    title: "N + 이/가 있어요 / 없어요 (Có / Không có)",
                    level: "Sơ cấp 1",
                    explanation: "Biểu thị sự tồn tại hoặc sở hữu của người/vật.",
                    formula: "Danh từ + 이/가 있어요 (có) / 없어요 (không có)",
                    examples: [
                        GrammarExample(ko: "교실에 컴퓨터가 있어요.", vi: "Trong phòng học có máy tính."),
                        GrammarExample(ko: "시간이 없어요.", vi: "Tôi không có thời gian.")
                    ]
                )
            ]
        ),
        LessonItem(
            level: "Sơ cấp 1",
            unitNumber: 4,
            title: "Bài 4: Mua sắm & Giá cả",
            koreanTitle: "제4과: 쇼핑과 가격",
            objective: "Hỏi giá tiền, đếm số thuần Hàn và Hán Hàn khi đi mua sắm.",
            dialogue: [
                DialogueLine(speaker: "Khách", korean: "이 사과 얼마예요?", romanization: "I sagwa eolmayeyo?", vietnamese: "Quả táo này bao nhiêu tiền?"),
                DialogueLine(speaker: "Chủ quán", korean: "한 개에 이천 원이에요. 아주 맛있어요.", romanization: "Han gaee icheon wonieyo. Aju masisseoyo.", vietnamese: "Một quả 2.000 won. Rất ngon đấy ạ."),
                DialogueLine(speaker: "Khách", korean: "그럼 사과 세 개 주세요.", romanization: "Geureom sagwa se gae juseyo.", vietnamese: "Vậy cho tôi 3 quả táo nhé.")
            ],
            keyVocab: [
                VocabWord(category: "Mua sắm", korean: "얼마", hanViet: "", vietnamese: "Bao nhiêu (tiền)", exampleKo: "모두 얼마예요?", exampleVi: "Tất cả bao nhiêu tiền ạ?"),
                VocabWord(category: "Ẩm thực", korean: "사과", hanViet: "Sa quả", vietnamese: "Quả táo", exampleKo: "사과가 달아요.", exampleVi: "Quả táo ngọt.")
            ],
            grammarPoints: [
                GrammarPoint(
                    title: "N + 주세요 (Hãy cho tôi...)",
                    level: "Sơ cấp 1",
                    explanation: "Dùng để yêu cầu hoặc gọi món một cách lịch sự.",
                    formula: "Danh từ + (Số lượng) + 주세요",
                    examples: [
                        GrammarExample(ko: "김밥 두 줄 주세요.", vi: "Cho tôi 2 cuộn kimbap."),
                        GrammarExample(ko: "물 좀 주세요.", vi: "Cho tôi xin chút nước.")
                    ]
                )
            ]
        ),
        LessonItem(
            level: "Sơ cấp 2",
            unitNumber: 1,
            title: "Bài 1 (SC2): Quê hương & Thời tiết",
            koreanTitle: "제1과: 고향과 날씨",
            objective: "Miêu tả thời tiết bốn mùa và khí hậu Việt Nam - Hàn Quốc.",
            dialogue: [
                DialogueLine(speaker: "Hana", korean: "하노이 날씨가 어때요?", romanization: "Hanoi nalssiga eottaeyo?", vietnamese: "Thời tiết Hà Nội thế nào?"),
                DialogueLine(speaker: "Nam", korean: "요즘은 가을이라서 날씨가 선선하고 좋아요.", romanization: "Yojeumeun gaeuriraseo nalssiga seonseonhago joayo.", vietnamese: "Dạo này là mùa thu nên thời tiết mát mẻ và dễ chịu.")
            ],
            keyVocab: [
                VocabWord(category: "Du lịch", korean: "날씨", hanViet: "", vietnamese: "Thời tiết", exampleKo: "오늘 날씨가 맑아요.", exampleVi: "Hôm nay thời tiết trong xanh."),
                VocabWord(category: "Du lịch", korean: "선선하다", hanViet: "", vietnamese: "Mát mẻ", exampleKo: "가을 바람이 선선해요.", exampleVi: "Gió mùa thu mát mẻ.")
            ],
            grammarPoints: [
                GrammarPoint(
                    title: "A/V + 아서/어서 (Vì... nên...)",
                    level: "Sơ cấp 2",
                    explanation: "Chỉ nguyên nhân - kết quả tự nhiên. Không dùng với câu mệnh lệnh hoặc thỉnh dụ.",
                    formula: "Gốc tính từ/động từ + 아서/어서",
                    examples: [
                        GrammarExample(ko: "비가 와서 집에 있었어요.", vi: "Vì trời mưa nên tôi đã ở nhà."),
                        GrammarExample(ko: "배가 고파서 밥을 먹었어요.", vi: "Vì đói bụng nên tôi đã ăn cơm.")
                    ]
                )
            ]
        ),
        LessonItem(
            level: "Trung cấp",
            unitNumber: 1,
            title: "Bài 1 (TC): Cuộc sống & Văn hóa",
            koreanTitle: "제1과: 생활과 문화",
            objective: "Thảo luận về thói quen sinh hoạt, công việc và giao tiếp công sở.",
            dialogue: [
                DialogueLine(speaker: "Trưởng phòng", korean: "한국 회사 생활에 많이 익숙해졌어요?", romanization: "Hanguk hoesa saenghware mani iksukhaejyeosseoyo?", vietnamese: "Bạn đã quen nhiều với cuộc sống công ty Hàn Quốc chưa?"),
                DialogueLine(speaker: "Nhân viên", korean: "네, 동료들이 잘 도와준 덕분에 빨리 적응했어요.", romanization: "Ne, dongnyodeuri jal dowajun deokbune ppalli jeogeunghaesseoyo.", vietnamese: "Vâng, nhờ các đồng nghiệp giúp đỡ tận tình nên tôi đã thích nghi nhanh ạ.")
            ],
            keyVocab: [
                VocabWord(category: "Công sở", korean: "적응하다", hanViet: "Thích ứng", vietnamese: "Thích nghi", exampleKo: "새로운 환경에 적응하다.", exampleVi: "Thích nghi với môi trường mới."),
                VocabWord(category: "Công sở", korean: "동료", hanViet: "Đồng liêu", vietnamese: "Đồng nghiệp", exampleKo: "회사 동료와 점심을 먹어요.", exampleVi: "Ăn trưa cùng đồng nghiệp công ty.")
            ],
            grammarPoints: [
                GrammarPoint(
                    title: "V + (으)ㄴ 덕분에 (Nhờ vào...)",
                    level: "Trung cấp",
                    explanation: "Biểu thị nguyên nhân tích cực mang lại kết quả tốt đẹp.",
                    formula: "Động từ + (으)ㄴ 덕분에 | Danh từ + 덕분에",
                    examples: [
                        GrammarExample(ko: "선생님 덕분에 한국어를 잘하게 되었어요.", vi: "Nhờ có cô giáo mà tôi đã giỏi tiếng Hàn.")
                    ]
                )
            ]
        )
    ]

    static let allVocabulary: [VocabWord] = [
        VocabWord(category: "Gia đình", korean: "부모님", hanViet: "Phụ mẫu", vietnamese: "Bố mẹ", exampleKo: "부모님을 사랑해요.", exampleVi: "Tôi yêu bố mẹ."),
        VocabWord(category: "Gia đình", korean: "오빠 / 형", hanViet: "", vietnamese: "Anh trai (nữ gọi / nam gọi)", exampleKo: "우리 오빠는 의사예요.", exampleVi: "Anh trai tôi là bác sĩ."),
        VocabWord(category: "Gia đình", korean: "언니 / 누나", hanViet: "", vietnamese: "Chị gái (nữ gọi / nam gọi)", exampleKo: "언니와 같이 쇼핑해요.", exampleVi: "Tôi đi mua sắm cùng chị gái."),
        VocabWord(category: "Gia đình", korean: "동생", hanViet: "Đồng sinh", vietnamese: "Em (trai/gái)", exampleKo: "제 동생은 중학생이에요.", exampleVi: "Em tôi là học sinh cấp 2."),
        VocabWord(category: "Trường học", korean: "교실", hanViet: "Giáo thất", vietnamese: "Phòng học", exampleKo: "교실에 학생이 많아요.", exampleVi: "Trong phòng học có nhiều học sinh."),
        VocabWord(category: "Trường học", korean: "숙제", hanViet: "Túc đề", vietnamese: "Bài tập về nhà", exampleKo: "오늘 숙제가 어려워요.", exampleVi: "Bài tập về nhà hôm nay khó."),
        VocabWord(category: "Trường học", korean: "시험", hanViet: "Thí nghiệm", vietnamese: "Kỳ thi, bài kiểm tra", exampleKo: "다음 주에 한국어 시험이 있어요.", exampleVi: "Tuần sau có bài kiểm tra tiếng Hàn."),
        VocabWord(category: "Ẩm thực", korean: "불고기", hanViet: "", vietnamese: "Thịt bò nướng Bulgogi", exampleKo: "불고기가 정말 맛있어요.", exampleVi: "Món Bulgogi thực sự rất ngon."),
        VocabWord(category: "Ẩm thực", korean: "김치찌개", hanViet: "", vietnamese: "Canh kim chi", exampleKo: "김치찌개는 조금 매워요.", exampleVi: "Canh kim chi hơi cay một chút."),
        VocabWord(category: "Ẩm thực", korean: "아이스 아메리카노", hanViet: "", vietnamese: "Cà phê Americano đá", exampleKo: "아이스 아메리카노 한 잔 주세요.", exampleVi: "Cho tôi một ly Americano đá."),
        VocabWord(category: "Mua sắm", korean: "깎아 주세요", hanViet: "", vietnamese: "Hãy giảm giá cho tôi", exampleKo: "조금만 깎아 주세요.", exampleVi: "Giảm giá cho tôi một chút đi ạ."),
        VocabWord(category: "Mua sắm", korean: "영수증", hanViet: "Lĩnh thu chứng", vietnamese: "Hóa đơn", exampleKo: "영수증 필요하세요?", exampleVi: "Quý khách có cần hóa đơn không ạ?"),
        VocabWord(category: "Du lịch", korean: "지하철역", hanViet: "Địa hạ thiết dịch", vietnamese: "Ga tàu điện ngầm", exampleKo: "지하철역이 어디에 있어요?", exampleVi: "Ga tàu điện ngầm ở đâu vậy ạ?"),
        VocabWord(category: "Du lịch", korean: "공항", hanViet: "Không cảng", vietnamese: "Sân bay", exampleKo: "인천 공항으로 가 주세요.", exampleVi: "Làm ơn cho tôi đến sân bay Incheon."),
        VocabWord(category: "Công sở", korean: "회의", hanViet: "Hội nghị", vietnamese: "Cuộc họp", exampleKo: "오후 2시에 회의가 시작돼요.", exampleVi: "Cuộc họp bắt đầu lúc 2 giờ chiều."),
        VocabWord(category: "Công sở", korean: "출근하다", hanViet: "Xuất cần", vietnamese: "Đi làm", exampleKo: "아침 8시에 출근해요.", exampleVi: "Tôi đi làm lúc 8 giờ sáng.")
    ]
}

// MARK: - MAIN VIEWS
struct ContentView: View {
    @StateObject private var speech = SpeechManager()
    @StateObject private var gemini = GeminiService()
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            CurriculumView(speech: speech)
                .tabItem {
                    Label("Giáo trình", systemImage: "book.fill")
                }
                .tag(0)

            VocabGrammarView(speech: speech)
                .tabItem {
                    Label("Từ vựng & NP", systemImage: "character.book.closed.fill")
                }
                .tag(1)

            AISkillsView(speech: speech, gemini: gemini)
                .tabItem {
                    Label("Luyện 4 KN AI", systemImage: "sparkles")
                }
                .tag(2)

            VoiceSettingsView(speech: speech, gemini: gemini)
                .tabItem {
                    Label("Giọng đọc & AI", systemImage: "slider.horizontal.3")
                }
                .tag(3)
        }
        .tint(Color(red: 0.25, green: 0.35, blue: 0.90))
    }
}

struct CurriculumView: View {
    @ObservedObject var speech: SpeechManager
    @State private var selectedLevel = "Tất cả"
    let levels = ["Tất cả", "Sơ cấp 1", "Sơ cấp 2", "Trung cấp"]

    var filteredLessons: [LessonItem] {
        if selectedLevel == "Tất cả" { return CurriculumData.lessons }
        return CurriculumData.lessons.filter { $0.level == selectedLevel }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(levels, id: \.self) { lvl in
                            Button {
                                selectedLevel = lvl
                            } label: {
                                Text(lvl)
                                    .font(.subheadline.bold())
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(selectedLevel == lvl ? Color.blue : Color(.systemGray6))
                                    .foregroundColor(selectedLevel == lvl ? .white : .primary)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    .padding()
                }

                List(filteredLessons) { lesson in
                    NavigationLink(destination: LessonDetailView(lesson: lesson, speech: speech)) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(lesson.level)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.blue.opacity(0.15))
                                    .foregroundColor(.blue)
                                    .cornerRadius(6)
                                Text(lesson.koreanTitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Text(lesson.title)
                                .font(.headline)
                            Text(lesson.objective)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Tiếng Hàn Tổng Hợp")
        }
    }
}

struct LessonDetailView: View {
    let lesson: LessonItem
    @ObservedObject var speech: SpeechManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Hội thoại chuẩn", systemImage: "bubble.left.and.bubble.right.fill")
                            .font(.headline)
                        Spacer()
                        Button {
                            let fullText = lesson.dialogue.map { $0.korean }.joined(separator: " ")
                            speech.speak(fullText)
                        } label: {
                            Label("Nghe cả bài", systemImage: "speaker.wave.2.fill")
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.blue)
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                        }
                    }

                    ForEach(lesson.dialogue) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(line.speaker)
                                    .font(.caption.bold())
                                    .foregroundColor(.blue)
                                Spacer()
                                Button {
                                    speech.speak(line.korean)
                                } label: {
                                    Image(systemName: "speaker.wave.2.circle.fill")
                                        .font(.title3)
                                        .foregroundColor(.blue)
                                }
                                Button {
                                    speech.speak(line.korean, slow: true)
                                } label: {
                                    Text("0.7x")
                                        .font(.caption2.bold())
                                        .padding(4)
                                        .background(Color.orange.opacity(0.2))
                                        .foregroundColor(.orange)
                                        .cornerRadius(4)
                                }
                            }
                            Text(line.korean)
                                .font(.body.bold())
                            Text(line.romanization)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(line.vietnamese)
                                .font(.subheadline)
                                .foregroundColor(.primary.opacity(0.85))
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Label("Ngữ pháp trọng tâm", systemImage: "text.book.closed.fill")
                        .font(.headline)
                    ForEach(lesson.grammarPoints) { gp in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(gp.title)
                                .font(.headline)
                                .foregroundColor(.indigo)
                            Text(gp.formula)
                                .font(.caption.monospaced())
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.indigo.opacity(0.1))
                                .cornerRadius(8)
                            Text(gp.explanation)
                                .font(.subheadline)
                            ForEach(gp.examples) { ex in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(ex.ko).font(.subheadline.bold())
                                        Text(ex.vi).font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        speech.speak(ex.ko)
                                    } label: {
                                        Image(systemName: "play.circle.fill")
                                            .font(.title3)
                                            .foregroundColor(.indigo)
                                    }
                                }
                            }
                        }
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }
                }
            }
            .padding()
        }
        .navigationTitle(lesson.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct VocabGrammarView: View {
    @ObservedObject var speech: SpeechManager
    @State private var selectedCategory = "Tất cả"
    @State private var isFlashcardMode = false
    @State private var cardIndex = 0
    @State private var isFlipped = false

    let categories = ["Tất cả", "Gia đình", "Trường học", "Ẩm thực", "Mua sắm", "Du lịch", "Công sở"]

    var filteredWords: [VocabWord] {
        let combined = CurriculumData.allVocabulary + CurriculumData.lessons.flatMap { $0.keyVocab }
        if selectedCategory == "Tất cả" { return combined }
        return combined.filter { $0.category == selectedCategory }
    }

    var body: some View {
        NavigationStack {
            VStack {
                Picker("Chế độ", selection: $isFlashcardMode) {
                    Text("Danh sách từ vựng").tag(false)
                    Text("Flashcard lật thẻ").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(categories, id: \.self) { cat in
                            Button {
                                selectedCategory = cat
                                cardIndex = 0
                                isFlipped = false
                            } label: {
                                Text(cat)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selectedCategory == cat ? Color.blue : Color(.systemGray6))
                                    .foregroundColor(selectedCategory == cat ? .white : .primary)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    .padding(.horizontal)
                }

                if isFlashcardMode {
                    if !filteredWords.isEmpty {
                        let safeIndex = min(cardIndex, filteredWords.count - 1)
                        let word = filteredWords[safeIndex]
                        Spacer()
                        VStack(spacing: 16) {
                            Text("\(safeIndex + 1) / \(filteredWords.count)")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)

                            ZStack {
                                RoundedRectangle(cornerRadius: 24)
                                    .fill(isFlipped ? Color.indigo.opacity(0.12) : Color.blue.opacity(0.12))
                                    .frame(height: 260)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 24)
                                            .stroke(isFlipped ? Color.indigo : Color.blue, lineWidth: 2)
                                    )

                                VStack(spacing: 12) {
                                    if !isFlipped {
                                        Text(word.category)
                                            .font(.caption.bold())
                                            .foregroundColor(.blue)
                                        Text(word.korean)
                                            .font(.system(size: 36, weight: .bold))
                                        Button {
                                            speech.speak(word.korean)
                                        } label: {
                                            Label("Nghe phát âm", systemImage: "speaker.wave.2.fill")
                                                .font(.subheadline.bold())
                                                .padding(.horizontal, 16)
                                                .padding(.vertical, 8)
                                                .background(Color.blue)
                                                .foregroundColor(.white)
                                                .clipShape(Capsule())
                                        }
                                        Text("Chạm vào thẻ để lật nghĩa")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    } else {
                                        Text(word.vietnamese)
                                            .font(.title2.bold())
                                            .foregroundColor(.indigo)
                                        if !word.hanViet.isEmpty {
                                            Text("Hán Việt: \(word.hanViet)")
                                                .font(.caption.bold())
                                                .foregroundColor(.orange)
                                        }
                                        Divider().padding(.horizontal, 30)
                                        Text(word.exampleKo)
                                            .font(.body.bold())
                                        Text(word.exampleVi)
                                            .font(.subheadline)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding()
                            }
                            .padding(.horizontal)
                            .onTapGesture {
                                withAnimation(.spring()) {
                                    isFlipped.toggle()
                                }
                            }

                            HStack(spacing: 30) {
                                Button {
                                    cardIndex = (safeIndex - 1 + filteredWords.count) % filteredWords.count
                                    isFlipped = false
                                } label: {
                                    Label("Trước", systemImage: "arrow.left.circle.fill")
                                        .font(.headline)
                                }
                                Button {
                                    cardIndex = (safeIndex + 1) % filteredWords.count
                                    isFlipped = false
                                } label: {
                                    Label("Tiếp", systemImage: "arrow.right.circle.fill")
                                        .font(.headline)
                                }
                            }
                        }
                        Spacer()
                    }
                } else {
                    List(filteredWords) { word in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(word.korean)
                                        .font(.headline)
                                    if !word.hanViet.isEmpty {
                                        Text("[\(word.hanViet)]")
                                            .font(.caption)
                                            .foregroundColor(.orange)
                                    }
                                }
                                Text(word.vietnamese)
                                    .font(.subheadline)
                                    .foregroundColor(.blue)
                                Text("\(word.exampleKo) — \(word.exampleVi)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button {
                                speech.speak(word.korean)
                            } label: {
                                Image(systemName: "speaker.wave.2.circle.fill")
                                    .font(.title2)
                                    .foregroundColor(.blue)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Kho Từ Vựng & Ngữ Pháp")
        }
    }
}

struct AISkillsView: View {
    @ObservedObject var speech: SpeechManager
    @ObservedObject var gemini: GeminiService
    @State private var mode = 0

    @State private var targetSentence = "안녕하세요? 오늘 날씨가 정말 좋네요."
    @State private var speakingFeedback = ""

    @State private var essayInput = ""
    @State private var writingFeedback = ""
    @State private var isAnalyzing = false

    @State private var chatInput = ""
    @State private var messages: [ChatMessage] = [
        ChatMessage(isUser: false, text: "안녕하세요! Tôi là Gia sư AI tiếng Hàn của bạn. Bạn muốn luyện giao tiếp tình huống nào hay hỏi ngữ pháp gì hôm nay?")
    ]

    var body: some View {
        NavigationStack {
            VStack {
                Picker("Kỹ năng", selection: $mode) {
                    Text("Luyện Nói").tag(0)
                    Text("Luyện Viết").tag(1)
                    Text("Gia Sư AI").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if mode == 0 {
                    ScrollView {
                        VStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Câu mẫu luyện phát âm:")
                                    .font(.caption.bold())
                                    .foregroundColor(.secondary)
                                Text(targetSentence)
                                    .font(.title3.bold())
                                HStack {
                                    Button {
                                        speech.speak(targetSentence)
                                    } label: {
                                        Label("Nghe mẫu", systemImage: "speaker.wave.2.fill")
                                            .font(.subheadline.bold())
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(Color.blue)
                                            .foregroundColor(.white)
                                            .clipShape(Capsule())
                                    }
                                    Button {
                                        let samples = [
                                            "안녕하세요? 오늘 날씨가 정말 좋네요.",
                                            "한국 음식을 아주 좋아해서 매일 먹어요.",
                                            "지하철역까지 어떻게 가야 해요?",
                                            "내일 친구와 같이 도서관에서 공부할 거예요."
                                        ]
                                        targetSentence = samples.randomElement() ?? targetSentence
                                        speech.recognizedText = ""
                                        speakingFeedback = ""
                                    } label: {
                                        Label("Đổi câu", systemImage: "arrow.triangle.2.circlepath")
                                            .font(.subheadline.bold())
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(Color(.systemGray5))
                                            .foregroundColor(.primary)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(16)

                            Button {
                                speech.requestPermissions { granted in
                                    if granted {
                                        if speech.isRecording {
                                            speech.stopRecording()
                                        } else {
                                            speech.startRecording()
                                        }
                                    }
                                }
                            } label: {
                                VStack(spacing: 8) {
                                    Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                                        .font(.system(size: 56))
                                        .foregroundColor(speech.isRecording ? .red : .blue)
                                    Text(speech.isRecording ? "Đang nghe... Bấm để dừng" : "Bấm để đọc tiếng Hàn")
                                        .font(.headline)
                                }
                                .padding()
                            }

                            if !speech.recognizedText.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Máy nhận diện giọng bạn:")
                                        .font(.caption.bold())
                                        .foregroundColor(.secondary)
                                    Text(speech.recognizedText)
                                        .font(.body.bold())
                                        .foregroundColor(.indigo)

                                    Button("Chấm điểm phát âm bằng AI") {
                                        Task {
                                            isAnalyzing = true
                                            let prompt = "So sánh câu tiếng Hàn mẫu: '\(targetSentence)' và câu người học đọc được nhận diện thành: '\(speech.recognizedText)'. Chấm điểm trên thang 100, chỉ ra âm tiết nào phát âm chưa chuẩn và hướng dẫn cách sửa bằng tiếng Việt ngắn gọn, dễ hiểu."
                                            speakingFeedback = (try? await gemini.generateResponse(prompt: prompt)) ?? "Lỗi kết nối AI"
                                            isAnalyzing = false
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                                .padding()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.secondarySystemBackground))
                                .cornerRadius(12)
                            }

                            if isAnalyzing {
                                ProgressView("AI đang phân tích...")
                            }

                            if !speakingFeedback.isEmpty {
                                Text(speakingFeedback)
                                    .font(.subheadline)
                                    .padding()
                                    .background(Color.green.opacity(0.1))
                                    .cornerRadius(12)
                            }
                        }
                        .padding()
                    }
                } else if mode == 1 {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Nhập đoạn văn hoặc câu tiếng Hàn của bạn:")
                                .font(.headline)
                            TextEditor(text: $essayInput)
                                .frame(height: 140)
                                .padding(8)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.gray.opacity(0.3)))

                            Button {
                                guard !essayInput.isEmpty else { return }
                                Task {
                                    isAnalyzing = true
                                    let prompt = "Hãy chấm bài viết tiếng Hàn sau cho học viên Việt Nam: '\(essayInput)'. 1. Sửa lỗi chính tả, tiểu từ, chia đuôi câu. 2. Viết lại phiên bản tự nhiên như người bản xứ. 3. Giải thích ngắn gọn bằng tiếng Việt."
                                    writingFeedback = (try? await gemini.generateResponse(prompt: prompt)) ?? "Lỗi kết nối"
                                    isAnalyzing = false
                                }
                            } label: {
                                Label("Chấm lỗi & Sửa tự nhiên với AI", systemImage: "wand.and.stars")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding()
                                    .background(Color.blue)
                                    .foregroundColor(.white)
                                    .cornerRadius(12)
                            }

                            if isAnalyzing { ProgressView("Đang chấm bài...") }

                            if !writingFeedback.isEmpty {
                                Text(writingFeedback)
                                    .font(.subheadline)
                                    .padding()
                                    .background(Color(.secondarySystemBackground))
                                    .cornerRadius(12)
                            }
                        }
                        .padding()
                    }
                } else {
                    VStack {
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(messages) { msg in
                                    HStack {
                                        if msg.isUser { Spacer() }
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(msg.text)
                                                .font(.subheadline)
                                            if !msg.isUser {
                                                Button {
                                                    speech.speak(msg.text)
                                                } label: {
                                                    Label("Đọc", systemImage: "speaker.wave.2.fill")
                                                        .font(.caption2.bold())
                                                }
                                            }
                                        }
                                        .padding(12)
                                        .background(msg.isUser ? Color.blue : Color(.secondarySystemBackground))
                                        .foregroundColor(msg.isUser ? .white : .primary)
                                        .cornerRadius(16)
                                        if !msg.isUser { Spacer() }
                                    }
                                }
                            }
                            .padding()
                        }

                        HStack {
                            TextField("Hỏi ngữ pháp hoặc chat tiếng Hàn...", text: $chatInput)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                let userText = chatInput
                                guard !userText.isEmpty else { return }
                                chatInput = ""
                                messages.append(ChatMessage(isUser: true, text: userText))
                                Task {
                                    let prompt = "Bạn là gia sư tiếng Hàn thân thiện cho người Việt (theo giáo trình Tiếng Hàn Tổng Hợp). Hãy trả lời tin nhắn sau bằng tiếng Hàn kèm dịch nghĩa tiếng Việt rõ ràng: \(userText)"
                                    let reply = (try? await gemini.generateResponse(prompt: prompt)) ?? "Lỗi kết nối"
                                    messages.append(ChatMessage(isUser: false, text: reply))
                                }
                            } label: {
                                Image(systemName: "paperplane.fill")
                                    .padding(10)
                                    .background(Color.blue)
                                    .foregroundColor(.white)
                                    .clipShape(Circle())
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Luyện Kỹ Năng AI")
        }
    }
}

struct VoiceSettingsView: View {
    @ObservedObject var speech: SpeechManager
    @ObservedObject var gemini: GeminiService

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Tùy chỉnh giọng đọc tiếng Hàn (Hết trầm)")) {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Cao độ giọng (Pitch):")
                            Spacer()
                            Text(String(format: "%.2fx", speech.voicePitch))
                                .bold()
                                .foregroundColor(.blue)
                        }
                        Slider(value: $speech.voicePitch, in: 0.8...1.6, step: 0.04)
                        Text("Mặc định được đặt ở 1.28x giúp giọng đọc sáng, thanh và rõ ràng hơn.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Tốc độ đọc (Rate):")
                            Spacer()
                            Text(String(format: "%.2f", speech.voiceRate))
                                .bold()
                                .foregroundColor(.blue)
                        }
                        Slider(value: $speech.voiceRate, in: 0.30...0.60, step: 0.02)
                    }

                    if !speech.availableKoreanVoices.isEmpty {
                        Picker("Chọn giọng hệ thống iOS", selection: $speech.selectedVoiceID) {
                            ForEach(speech.availableKoreanVoices, id: \.identifier) { voice in
                                Text("\(voice.name) (\(voice.quality == .enhanced ? "Chất lượng cao" : "Tiêu chuẩn"))")
                                    .tag(voice.identifier)
                            }
                        }
                    }

                    Button {
                        speech.speak("안녕하세요! 한국어 공부가 정말 재미있어요. 함께 열심히 공부합시다!")
                    } label: {
                        Label("Nghe thử giọng đọc hiện tại", systemImage: "speaker.wave.3.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Section(header: Text("Cấu hình Gemini AI")) {
                    SecureField("Dán Gemini API Key của bạn vào đây", text: $gemini.apiKey)
                    Text("Lấy API Key miễn phí tại aistudio.google.com để bật tính năng chấm phát âm, sửa bài viết và gia sư chat.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Giọng đọc & Cài đặt")
        }
    }
}

@main
struct KMasterAIApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
