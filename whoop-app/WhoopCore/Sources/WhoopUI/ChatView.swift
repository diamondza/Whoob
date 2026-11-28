import SwiftUI
import Charts
import WhoopCore
#if canImport(UIKit)
import UIKit
import PhotosUI
#endif

struct ChatMessage: Identifiable, Equatable, Codable {
  let id = UUID(); let fromUser: Bool; let text: String
  var imageJPEG: String? = nil                                  // optional attached image (base64) shown in the bubble
  enum CodingKeys: String, CodingKey { case fromUser, text, imageJPEG }   // id regenerates on load
}

/// Durable chat history — survives leaving the screen AND app relaunches, so the user can scroll back
/// through old conversations. File-backed (chatlog.json), capped at 300 messages.
final class ChatStore: ObservableObject {
  static let shared = ChatStore()
  @Published var messages: [ChatMessage] = []
  var chatVisible = false                                      // true while the Coach Chat screen is on-screen
  // A pre-composed draft handed to the chat from elsewhere (e.g. "Ask the coach about tonight") — the input is
  // filled + an optional graph snapshot attached, but NOTHING is sent until the user taps send themselves.
  @Published var seedText: String? = nil
  var seedImageJPEG: String? = nil                            // base64 JPEG of the hypnogram, attached to that draft
  func seed(_ text: String, image: String? = nil) { seedImageJPEG = image; seedText = text }
  private var url: URL {   // per-account chat log (multi-account)
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("chatlog_\(WhoopBLE.activeAccountID).json")
  }
  /// Reload from the now-active account's chat log — called after switching accounts (P4).
  func reload() {
    messages = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([ChatMessage].self, from: $0) }?
      .filter { $0.text != "…" } ?? []
  }
  private var writeOptions: Data.WritingOptions {
#if os(iOS)
    return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
#else
    return [.atomic]
#endif
  }
  private init() {
    if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([ChatMessage].self, from: d) {
      messages = m.filter { $0.text != "…" }                  // drop a placeholder stranded by an app kill
    }
  }
  func save() {
    if messages.count > 300 { messages.removeFirst(messages.count - 300) }
    if let d = try? JSONEncoder().encode(messages) { try? d.write(to: url, options: writeOptions) }
  }
  var exportText: String {
    let rows = messages.filter { $0.text != "…" }.map { msg in
      let side = msg.fromUser ? "User" : "Coach"
      let attachment = msg.imageJPEG == nil ? "" : " [image attachment omitted]"
      return "\(side): \(msg.text)\(attachment)"
    }
    guard !rows.isEmpty else { return "GenieMax chat history: empty" }
    return "# GenieMax chat history\n\n" + rows.joined(separator: "\n\n")
  }
  func clear() {
    messages.removeAll()
    try? FileManager.default.removeItem(at: url)
  }
  /// Recent turns for the LLM (multi-turn coherence — follow-up answers need what was said before).
  func transcript(last n: Int = 8) -> String {
    messages.suffix(n).filter { $0.text != "…" }
      .map { ($0.fromUser ? "User: " : "Coach: ") + $0.text }.joined(separator: "\n")
  }
}

/// Which AI backend + how to reach it. provider 0 = Anthropic native; 1 = OpenAI-compatible (OpenRouter / OpenAI /
/// local Ollama-LM Studio). For OpenAI-compatible, `baseURL` is e.g. https://openrouter.ai/api/v1 and `model` e.g.
/// google/gemini-2.5-flash. Key lives in Keychain.
public struct LLMConfig: Equatable {
  public let provider: Int, baseURL: String, model: String, apiKey: String
  public init(provider: Int, baseURL: String, model: String, apiKey: String) {
    self.provider = provider; self.baseURL = baseURL; self.model = model; self.apiKey = apiKey
  }
  var hasKey: Bool { !apiKey.isEmpty }
  var anthropicModel: String { model.isEmpty ? "claude-sonnet-4-6" : model }
}

/// Cloud LLM upgrade. Runs only when the user opts in + supplies a key. Supports Anthropic native AND any
/// OpenAI-compatible endpoint (OpenRouter/OpenAI/local). Vision via base64. Default coach is the offline RuleCoach.
public enum LLMCoach {
  /// Last failure reason from a completion call — surfaced by the "Test AI" button so the user can see WHY a request
  /// failed (wrong provider, bad key, unknown model, network) instead of a silent offline fallback.
  public static var lastError: String? = nil

  /// Unified completion → reply text (or nil). Routes by provider; supports an optional JPEG (base64) for vision.
  static func complete(_ cfg: LLMConfig, system: String?, userText: String,
                       jpegBase64: String? = nil, maxTokens: Int = 400, temperature: Double? = nil) async -> String? {
    cfg.provider == 1 ? await openAI(cfg, system: system, userText: userText, jpegBase64: jpegBase64, maxTokens: maxTokens, temperature: temperature)
                      : await anthropic(cfg, system: system, userText: userText, jpegBase64: jpegBase64, maxTokens: maxTokens, temperature: temperature)
  }

  /// Self-improving memory: after an exchange, extract ONE new durable fact about the user worth remembering. Runs
  /// quietly in the background; returns nil when there's nothing new.
  public static func extractLearning(_ cfg: LLMConfig, exchange: String) async -> String? {
    let p = "You maintain long-term memory about a fitness-coaching user. From the exchange below, extract ONE NEW, "
      + "durable fact about the USER worth remembering across future chats — a preference, habit, goal, constraint, "
      + "schedule, or what works/doesn't for them. Write it as one short third-person line in English starting with "
      + "\"User \". If there is nothing genuinely new and durable, reply with exactly: NONE\n\n" + exchange
    let r = await complete(cfg, system: nil, userText: p, maxTokens: 60, temperature: 0.2)
    let t = (r ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return (t.isEmpty || t.uppercased().contains("NONE")) ? nil : t
  }

  /// One-shot connectivity test — returns a human-readable result for the Settings "Test AI" button.
  public static func test(_ cfg: LLMConfig) async -> String {
    guard cfg.hasKey else { return "✗ No API key saved" }
    lastError = nil
    let r = await complete(cfg, system: nil, userText: "Reply with exactly: OK", maxTokens: 10)
    if let r = r, !r.isEmpty { return "✓ Connected — model replied: " + String(r.prefix(40)) }
    return "✗ " + (lastError ?? "No response (check provider / model / network)")
  }

  static func anthropic(_ cfg: LLMConfig, system: String?, userText: String,
                        jpegBase64: String?, maxTokens: Int, temperature: Double? = nil) async -> String? {
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
    req.httpMethod = "POST"
    req.setValue(cfg.apiKey, forHTTPHeaderField: "x-api-key")
    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let content: Any = jpegBase64.map { [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0]],
                                         ["type": "text", "text": userText]] } ?? userText
    var body: [String: Any] = ["model": cfg.anthropicModel, "max_tokens": maxTokens,
                               "messages": [["role": "user", "content": content]]]
    if let s = system { body["system"] = s }
    if let t = temperature { body["temperature"] = t }
    guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return nil }
    req.httpBody = httpBody
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      if let code = (resp as? HTTPURLResponse)?.statusCode, code != 200 {
        lastError = "HTTP \(code): " + String(decoding: data, as: UTF8.self).prefix(220); return nil
      }
      guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let text = (obj["content"] as? [[String: Any]])?.first?["text"] as? String else {
        lastError = "Unexpected response: " + String(decoding: data, as: UTF8.self).prefix(220); return nil
      }
      return text
    } catch { lastError = error.localizedDescription; return nil }
  }

  /// Extra max_tokens for reasoning models (measured on OpenRouter: 21–64 thinking tokens for "Reply OK", ~1.1k for a
  /// short coach chat on Nemotron 3.5 Super VL). Every curated model allows ≥32k output tokens.
  static let reasoningHeadroom = 4096

  static func openAI(_ cfg: LLMConfig, system: String?, userText: String,
                     jpegBase64: String?, maxTokens: Int, temperature: Double? = nil) async -> String? {
    let base = cfg.baseURL.hasSuffix("/") ? String(cfg.baseURL.dropLast()) : cfg.baseURL
    guard let url = URL(string: base + "/chat/completions") else { return nil }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("Bearer \(cfg.apiKey)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let content: Any = jpegBase64.map { [["type": "text", "text": userText],
      ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\($0)"]]] } ?? userText
    var messages: [[String: Any]] = []
    if let s = system { messages.append(["role": "system", "content": s]) }
    messages.append(["role": "user", "content": content])
    // On OpenAI-compatible endpoints a reasoning model's hidden "thinking" counts against max_tokens, so the caller's
    // budget (sized for the visible answer) can be eaten entirely → content:null. Add fixed headroom: models that don't
    // reason stop at their natural length, so this only changes anything when thinking would have truncated the reply.
    var body: [String: Any] = ["model": cfg.model, "max_tokens": maxTokens + reasoningHeadroom, "messages": messages]
    if let t = temperature { body["temperature"] = t }
    guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return nil }
    req.httpBody = httpBody
    do {
      let (data, resp) = try await URLSession.shared.data(for: req)
      if let code = (resp as? HTTPURLResponse)?.statusCode, code != 200 {
        lastError = "HTTP \(code): " + openAIErrorText(data); return nil
      }
      guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = obj["choices"] as? [[String: Any]],
            let first = choices.first, let msg = first["message"] as? [String: Any] else {
        lastError = "Unexpected response: " + String(decoding: data, as: UTF8.self).prefix(220); return nil
      }
      // Reasoning models (Nemotron, Gemini 2.5+, GPT-5…) can spend the whole max_tokens budget thinking and come back
      // with content: null + finish_reason "length" — say so instead of a generic "unexpected response".
      guard let c = msg["content"] as? String, !c.isEmpty else {
        lastError = (first["finish_reason"] as? String) == "length"
          ? "Model spent the whole token budget reasoning and returned no text (finish_reason=length)"
          : "Empty reply from model: " + String(decoding: data, as: UTF8.self).prefix(220)
        return nil
      }
      return c
    } catch { lastError = error.localizedDescription; return nil }
  }

  /// OpenRouter wraps upstream failures as {"error":{"message":"Provider returned error","metadata":{"raw":"<upstream
  /// JSON>","provider_name":"Google AI Studio","is_byok":true}}}. The real reason lives in metadata.raw — past the old
  /// 220-char cut — so pull it out (plus provider / BYOK) for "Test AI" and the chat error bubble.
  static func openAIErrorText(_ data: Data) -> String {
    let rawText = String(decoding: data, as: UTF8.self)
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let err = obj["error"] as? [String: Any] else { return String(rawText.prefix(220)) }
    var msg = err["message"] as? String ?? ""
    if let meta = err["metadata"] as? [String: Any] {
      if let raw = meta["raw"] as? String {
        let inner = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
          .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
        msg += " — " + (inner ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      if let p = meta["provider_name"] as? String {
        msg += " [provider: \(p)" + ((meta["is_byok"] as? Bool) == true ? ", via your own BYOK key in OpenRouter settings" : "") + "]"
      }
    }
    return String((msg.isEmpty ? rawText : msg).prefix(400))
  }

  /// Full data-grounded coach answer: `system` carries the methodology + rules (CoachContext.systemPrompt()), `dossier`
  /// carries the user's real data (WhoopBLE.coachDossier()), `history` the recent turns (so follow-ups stay coherent).
  public static func ask(_ cfg: LLMConfig, system: String, dossier: String, history: String = "",
                         question: String, jpegBase64: String? = nil) async throws -> String {
    var u = dossier
    if !history.isEmpty { u += "\n\n# Conversation so far\n" + history }
    u += "\n\n# The user's question (answer THIS first)\n" + question
    let r = await complete(cfg, system: system, userText: u, jpegBase64: jpegBase64, maxTokens: 1600, temperature: 0.5)   // 0.5 = some variety, still grounded
    return r ?? ("(no response" + (lastError.map { " — " + $0 } ?? "") + ")")
  }
  // P1/P2 (s#7 p14c) — the meal-breakdown JSON contract shared by the text + photo estimators. Asks for a
  // per-ingredient split with macros (the FDA Nutrition-Facts core), a 0–100 health score, and dietary/allergen tags.
  private static let mealBreakdownSpec =
    "Reply with ONLY compact JSON, no other text: {\"name\":\"short meal name\",\"items\":[{\"name\":\"ingredient\"," +
    "\"amountG\":<grams>,\"kcal\":<int>,\"protein\":<g>,\"carbs\":<g>,\"fat\":<g>,\"sugar\":<g>,\"fiber\":<g>," +
    "\"satFat\":<g>,\"sodium\":<mg>,\"confidence\":<0-1>}],\"healthScore\":<0-100>,\"tags\":[\"vegan\"/\"keto\"/" +
    "\"gluten-free\"/\"high-protein\"/\"contains: nuts\"...]}. Break the meal into its component foods, one per item, " +
    "estimating grams and macros for each. healthScore = how nutritious the whole meal is. Omit any field you can't estimate."
  /// Quick Meal — estimate a full nutrition breakdown from a free-text/voice description.
  public static func estimateMeal(_ cfg: LLMConfig, description: String) async -> MealEstimate? {
    let p = "Estimate the nutrition of this meal: \"\(description)\". " + mealBreakdownSpec
    return (await complete(cfg, system: nil, userText: p, maxTokens: 700)).flatMap(MealParse.parse)
  }
  /// F3 — estimate a meal's nutrition breakdown from a photo (vision). Needs a vision-capable model.
  public static func estimateMeal(_ cfg: LLMConfig, jpegBase64: String) async -> MealEstimate? {
    let p = "Analyze the food in this photo. " + mealBreakdownSpec
    return (await complete(cfg, system: nil, userText: p, jpegBase64: jpegBase64, maxTokens: 700)).flatMap(MealParse.parse)
  }
  /// Extract a body-composition scan (InBody result sheet) from a photo via vision.
  public static func estimateBodyScan(_ cfg: LLMConfig, jpegBase64: String, ts: Double) async -> BodyScan? {
    let p = "This image is a body-composition result sheet (e.g. InBody). Read EVERY number on the sheet and reply with " +
      "ONLY compact JSON; OMIT any field you cannot read. Keys (all numbers, metric units): {\"weightKg\",\"bmi\"," +
      "\"bodyFatPct\",\"bodyFatMassKg\",\"leanKg\",\"smmKg\",\"bmr\",\"visceralFat\",\"bodyWaterL\",\"proteinKg\"," +
      "\"mineralsKg\",\"inbodyScore\",\"metabolicAge\",\"ecwTbw\",\"phaseAngle\",\"vatSat\",\"icwL\",\"ecwL\"," +
      "\"segLean\":{\"ra\",\"la\",\"tr\",\"rl\",\"ll\"},\"segFat\":{\"ra\",\"la\",\"tr\",\"rl\",\"ll\"}," +
      "\"segLeanPct\":{\"ra\",\"la\",\"tr\",\"rl\",\"ll\"},\"segFatPct\":{\"ra\",\"la\",\"tr\",\"rl\",\"ll\"}}. " +
      "leanKg = Fat Free Mass; smmKg = Skeletal Muscle Mass; bmr = Basal Metabolic Rate; visceralFat = Visceral Fat " +
      "Area cm² (or the Level number if no area); ecwTbw = ECW/TBW ratio (≈0.38); phaseAngle = Whole Body Phase Angle °; " +
      "icwL = Intracellular Water L; ecwL = Extracellular Water L. segLean/segFat = Segmental Lean/Fat Analysis in kg; " +
      "segLeanPct/segFatPct = the matching '% of ideal/normal' bar value per segment. Segment keys: ra=right arm, " +
      "la=left arm, tr=trunk, rl=right leg, ll=left leg. No text outside the JSON."
    guard let t = await complete(cfg, system: nil, userText: p, jpegBase64: jpegBase64, maxTokens: 900) else { return nil }
    return parseBodyScan(t, ts: ts)
  }
  static func parseBodyScan(_ text: String, ts: Double) -> BodyScan? { BodyScan.parse(fromJSON: text, ts: ts) }
}

/// Conversational coach screen. Uses the offline RuleCoach over the day's CoachContext.
#if canImport(UIKit)
struct ZoomImage: Identifiable { let id = UUID(); let image: UIImage }

/// Full-screen image viewer — CENTERED, pinch to zoom, double-tap to toggle, drag while zoomed, ✕ to close,
/// Share/Save via the system sheet (no photo-library permission needed). Buttons sit in a top overlay so the
/// image itself stays centered (the old .topTrailing ZStack was pushing the picture into the corner).
struct ImageZoomView: View {
  let image: UIImage
  @Environment(\.dismiss) private var dismiss
  @State private var scale: CGFloat = 1
  @State private var lastScale: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var lastOffset: CGSize = .zero
  @State private var saved = false
  var body: some View {
    ZStack {                                                     // default center alignment → image stays centered
      Color.black.ignoresSafeArea().onTapGesture { dismiss() }
      Image(uiImage: image).resizable().scaledToFit()
        .scaleEffect(scale).offset(offset)
        .gesture(SimultaneousGesture(
          MagnificationGesture().onChanged { scale = max(1, lastScale * $0) }
            .onEnded { _ in lastScale = scale; if scale <= 1 { withAnimation { offset = .zero; lastOffset = .zero } } },
          DragGesture().onChanged { v in if scale > 1 { offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) } }
            .onEnded { _ in lastOffset = offset }))
        .onTapGesture(count: 2) { withAnimation { if scale > 1 { scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero } else { scale = 2.5; lastScale = 2.5 } } }
    }
    .overlay(alignment: .top) {
      HStack(spacing: 20) {
        Spacer()
        Button {                                                 // one-tap save to Photos (needs NSPhotoLibraryAddUsageDescription)
          UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
          withAnimation { saved = true }
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { withAnimation { saved = false } }
        } label: {
          Image(systemName: saved ? "checkmark.circle.fill" : "square.and.arrow.down")
            .font(.title2).foregroundStyle(saved ? Color.green : .white.opacity(0.9))
        }.accessibilityLabel("Save image to Photos")
        Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.white.opacity(0.9)) }
      }.padding()
    }
  }
}
#endif

struct ChatView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var store = ChatStore.shared        // durable history (scroll back any time)
  private var messages: [ChatMessage] { store.messages }
  @State private var input = ""
  @State private var showJournal = false                      // today's journal sheet (opened from the toolbar)
  @State private var pendingImage: String? = nil              // a graph snapshot seeded with the draft, sent on tap
  #if canImport(UIKit)
  @State private var photoItem: PhotosPickerItem? = nil       // manual "+" image attach
  @State private var zoom: ZoomImage? = nil                   // tapped-to-enlarge image (full-screen viewer)
  #endif
  @State private var thinking = false                         // coach "…" bubble while waiting for the reply
  @State private var typing = ""                              // partial text of the bubble being typed in
  let suggestions = ["Why is my recovery like this?", "What should I train today?", "How was my sleep?"]

  var body: some View {
    if !ble.dataUnlocked { coachDataLockedView } else if ble.hasAPIKey { chatBody } else { coachLockedView }
  }

  // Login gate: signed out → the coach has no data to read; prompt sign-in (the catch-all for any deep-link here).
  private var coachDataLockedView: some View {
    VStack(spacing: 16) {
      Spacer()
      Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
      Text(L("Your data is locked")).font(.title3.bold())
      Text(L("Sign in to unlock your data, then chat with the coach about it."))
        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
      Button { AppRouter.shared.requestSignIn = true } label: {
        Label(L("Sign in"), systemImage: "lock.open.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
      }.buttonStyle(.borderedProminent).tint(Brand.accent)
      Spacer()
    }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
    .navigationTitle("Coach Chat").brandCanvas()
  }

  // Coach Chat is LOCKED until an AI provider + API key is configured (per-account). Every entry point that
  // would reach here also routes to Settings when locked; this is the catch-all so the chat screen itself never
  // opens without a key (e.g. notification deep-links).
  private var coachLockedView: some View {
    VStack(spacing: 16) {
      Spacer()
      Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
      Text(L("AI coach not set up")).font(.title3.bold())
      Text(L("Connect an AI provider and add an API key in Settings to chat with the coach. Everything else in the app works without it."))
        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
      Button { AppRouter.shared.openSettingsToAI() } label: {
        Label(L("Open Settings"), systemImage: "gearshape.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
      }.buttonStyle(.borderedProminent).tint(Brand.accent)
      Spacer()
    }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
    .navigationTitle("Coach Chat").brandCanvas()
  }

  private var chatBody: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 10) {
            ForEach(messages) { m in
              bubble(m)
              if m.id == lastCoachMsg?.id, !chips(of: m).isEmpty {   // quick-reply chips under the newest coach reply
                chipsRow(chips(of: m))
              }
            }
            if messages.count <= 1, !thinking {
              ForEach(suggestions, id: \.self) { s in
                Button { send(s) } label: { Text(L(s)).font(.caption).padding(10)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14)) }.buttonStyle(.plain)
              }
            }
            if !typing.isEmpty { typingBubble(typing) }           // bubble being typed in
            if thinking { thinkingBubble }                        // "…" before the reply lands
            Color.clear.frame(height: 1).id("chat-end")
          }.padding()
        }
        .scrollDismissesKeyboard(.interactively)                 // drag down to dismiss the keyboard
        .contentShape(Rectangle())
        .onTapGesture { dismissKeyboard() }                      // tap anywhere in the chat to hide the keyboard
        .onChange(of: messages.count) { _ in withAnimation { proxy.scrollTo("chat-end", anchor: .bottom) } }
        .onChange(of: typing) { _ in proxy.scrollTo("chat-end", anchor: .bottom) }
        .onChange(of: thinking) { _ in withAnimation { proxy.scrollTo("chat-end", anchor: .bottom) } }
        .onAppear { DispatchQueue.main.async { proxy.scrollTo("chat-end", anchor: .bottom) } }
      }
      #if canImport(UIKit)
      if let b64 = pendingImage, let data = Data(base64Encoded: b64), let ui = UIImage(data: data) {
        HStack(spacing: 8) {                                    // attached graph preview — sent with the next message
          Image(uiImage: ui).resizable().scaledToFit().frame(height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Brand.hairline))
          VStack(alignment: .leading, spacing: 2) {
            Text(L("Image attached")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(ble.visionPhotoUploadOptIn
                 ? "Sent to the chosen AI provider with your next message."
                 : "Kept local in chat history; AI photo uploads are off.")
              .font(.system(size: 10)).foregroundStyle(.tertiary)
          }
          Spacer()
          Button { pendingImage = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
        }.padding(.horizontal).padding(.top, 4)
      }
      #endif
      HStack(spacing: 10) {
        #if canImport(UIKit)
        PhotosPicker(selection: $photoItem, matching: .images) {     // manual "+" attach a photo/graph
          Image(systemName: "plus.circle").font(.title2).foregroundStyle(.secondary)
        }
        .accessibilityLabel(ble.visionPhotoUploadOptIn ? "Attach image to send with coach message" : "Attach image locally; AI photo uploads are off")
        .onChange(of: photoItem) { item in
          Task {
            if let data = try? await item?.loadTransferable(type: Data.self),
               let ui = UIImage(data: data), let jpeg = ui.jpegData(compressionQuality: 0.7) {
              await MainActor.run { pendingImage = jpeg.base64EncodedString() }
            }
          }
        }
        #endif
        Button { showJournal = true } label: { Image(systemName: "note.text").font(.title2).foregroundStyle(.secondary) }
          .accessibilityLabel(L("Open today's journal"))
        TextField("Ask your coach…", text: $input)
          .submitLabel(.send).onSubmit { send(input) }
          .padding(10).background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Brand.hairline))
        Button { send(input) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2).foregroundStyle(Brand.accent) }
      }.padding()
    }
    .navigationTitle("Coach Chat").brandCanvas()
    .sheet(isPresented: $showJournal) { JournalSheet(ble: ble) }
    .onAppear { loadSeed(); store.chatVisible = true; dailyOpener() }
    .onChange(of: store.seedText) { _ in loadSeed() }           // seeded from another screen → fill the draft now
    .onDisappear { store.chatVisible = false }
    #if canImport(UIKit)
    .fullScreenCover(item: $zoom) { ImageZoomView(image: $0.image) }
    #endif
  }

  func dismissKeyboard() {
    #if os(iOS)
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    #endif
  }
  /// Pull a draft seeded from another screen (e.g. "Ask the coach about tonight") into the input + attachment,
  /// then clear it so it doesn't re-fire. Nothing is sent — the user taps send.
  private func loadSeed() {
    guard let t = store.seedText else { return }
    input = t; pendingImage = store.seedImageJPEG
    store.seedText = nil; store.seedImageJPEG = nil
  }
  #if canImport(UIKit)
  /// Rasterize a coach-rendered chart so it can be opened full-screen (zoom) and saved to Photos, just like an
  /// attached image — the coach's charts are live SwiftUI views, not stored images, so we snapshot on tap.
  @MainActor private func renderChart(_ spec: CoachChartSpec) -> UIImage? {
    let v = CoachChartView(spec: spec).frame(width: 340, height: 240).padding(14)
      .background(Color.black).environment(\.colorScheme, .dark)
    let r = ImageRenderer(content: v); r.scale = 3
    return r.uiImage
  }
  #endif
  private var lastCoachMsg: ChatMessage? { messages.last(where: { !$0.fromUser && $0.text != "…" }) }
  /// Chips the coach attached to a reply via the trailing "[chips] a | b | c" line.
  func chips(of m: ChatMessage) -> [String] {
    guard !m.fromUser, let r = m.text.range(of: "[chips]") else { return [] }
    return m.text[r.upperBound...].split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }.prefix(3).map { String($0) }
  }
  func chipsRow(_ items: [String]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(items, id: \.self) { c in
          Button { send(c) } label: {
            Text(c).font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8)
              .background(Brand.accent.opacity(0.18), in: Capsule())
              .overlay(Capsule().strokeBorder(Brand.accent.opacity(0.4)))
          }.buttonStyle(.plain)
        }
      }
    }
  }

  /// Proactive daily opener — the coach speaks FIRST (rule-based, instant, no API): today's headline numbers + chips.
  func dailyOpener() {
    let day = WhoopBLE.today()
    guard UserDefaults.standard.string(forKey: "chat_opener_day") != day else { return }
    UserDefaults.standard.set(day, forKey: "chat_opener_day")
    var parts: [String] = []
    if let r = ble.recovery?.recovery { parts.append(L("Recovery") + " \(Int(r))%") }
    if let n = ble.historyDays.last, n.date == day, let s = n.sleepScore {
      parts.append(L("Sleep") + " \(Int(s))/100 (\(String(format: "%.1f", Double((n.deep ?? 0) + (n.rem ?? 0) + (n.light ?? 0)) / 60))h)")
    }
    parts.append(L("Strain") + String(format: " %.1f", ble.todayStrain) + (ble.live.strainTarget.map { String(format: " / %.0f", $0) } ?? ""))
    let head = parts.joined(separator: " · ")
    // Pick a greeting by what's most relevant right now (just trained / just woke / time of day), rotated by day so
    // it isn't the same line every morning. %@ = the user's name (verbatim).
    let workedOutToday = ble.workouts.contains { Calendar.current.isDateInToday(Date(timeIntervalSince1970: $0.start)) }
    let sleptLast = ble.historyDays.last.map { $0.date == day && $0.sleepScore != nil } ?? false
    let hour = Calendar.current.component(.hour, from: Date())
    var pool: [String]
    if workedOutToday { pool = ["Nice session today%@ — here's how it landed:", "Good work today%@. Here's the picture:"] }
    else if sleptLast && hour < 12 { pool = ["Morning%@ — here's how last night landed:", "Hope you slept well%@. Today so far:"] }
    else if hour >= 18 { pool = ["Evening%@ — here's how today went:", "Winding down%@? Here's your day:"] }
    else { pool = ["Hey%@ — here's where you stand:", "How's it going%@? Quick look:", "Good to see you%@. Today so far:"] }
    let doy = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
    let namePart = ble.userName.isEmpty ? "" : " \(ble.userName)"
    let hi = String(format: L(pool[doy % pool.count]), namePart)
    let text = hi + "\n" + head + "\n\n" + L("What should we dig into?")
      + "\n[chips] " + L("Why is my recovery like this?") + " | " + L("What should I train today?") + " | " + L("How was my sleep?")
    store.messages.append(.init(fromUser: false, text: text)); store.save()
  }

  @ViewBuilder func bubble(_ m: ChatMessage) -> some View {
    if m.fromUser {                                              // user bubble — hugs the text, pinned right
      HStack {
        Spacer(minLength: 48)
        VStack(alignment: .trailing, spacing: 6) {
          #if canImport(UIKit)
          if let b64 = m.imageJPEG, let data = Data(base64Encoded: b64), let ui = UIImage(data: data) {
            Image(uiImage: ui).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 170)
              .clipShape(RoundedRectangle(cornerRadius: 12))
              .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.hairline))
              .onTapGesture { zoom = ZoomImage(image: ui) }        // tap → full-screen viewer
          }
          #endif
          if !m.text.isEmpty {
            Text(m.text).font(.callout).lineSpacing(3)
              .fixedSize(horizontal: false, vertical: true)        // hug the text; wrap only when it reaches the spacer
              .padding(.horizontal, 14).padding(.vertical, 10)
              .background(Brand.accent.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
          }
        }
      }
    } else {                                                     // coach bubble — readable column, may embed a chart
      HStack {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(Array(CoachChartParse.segments(stripChips(m.text)).enumerated()), id: \.offset) { _, seg in
            if let spec = seg.chart {
              #if canImport(UIKit)
              CoachChartView(spec: spec)
                .overlay(alignment: .topTrailing) {                // hint: the chart can be opened full-screen
                  Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption2)
                    .foregroundStyle(.secondary).padding(6)
                }
                .contentShape(Rectangle())
                .onTapGesture { if let ui = renderChart(spec) { zoom = ZoomImage(image: ui) } }
              #else
              CoachChartView(spec: spec)
              #endif
            }
            else {                                               // blank-line paragraphs → clearly separated blocks
              ForEach(Array(seg.text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, para in
                if !para.trimmingCharacters(in: .whitespaces).isEmpty {
                  Text(para).font(.callout).lineSpacing(5)
                    .frame(maxWidth: 260, alignment: .leading)   // readable line length (~28-32 chars), not edge-to-edge
                    .fixedSize(horizontal: false, vertical: true)
                }
              }
            }
          }
        }.padding(12)
          .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
        Spacer(minLength: 40)
      }
    }
  }
  /// Coach "thinking" bubble — animated dots while waiting for the model.
  var thinkingBubble: some View {
    HStack {
      TypingDots().padding(.horizontal, 16).padding(.vertical, 14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
      Spacer(minLength: 40)
    }
  }
  /// Coach bubble for the text currently being typed in (char-by-char).
  func typingBubble(_ t: String) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(stripChips(t).components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, para in
          if !para.trimmingCharacters(in: .whitespaces).isEmpty {
            Text(para).font(.callout).lineSpacing(5)
              .frame(maxWidth: 260, alignment: .leading).fixedSize(horizontal: false, vertical: true)
          }
        }
      }.padding(12).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
      Spacer(minLength: 40)
    }
  }

  /// Remove the trailing "[chips] …" protocol line from the displayed text (it renders as buttons instead).
  func stripChips(_ t: String) -> String {
    guard let r = t.range(of: "[chips]") else { return t }
    return String(t[t.startIndex..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Split one model reply into SEPARATE chat bubbles, like a person sending several messages:
  /// every ```chart block becomes its own bubble, and "---" lines split text into further bubbles.
  /// The [chips] line re-attaches to the last bubble (it renders as buttons there). Capped at 8.
  static func splitReply(_ t: String) -> [String] {
    var chipsLine = ""
    var body = t
    if let r = t.range(of: "[chips]") {
      chipsLine = String(t[r.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
      body = String(t[t.startIndex..<r.lowerBound])
    }
    var bubbles: [String] = []
    for seg in CoachChartParse.segments(body) {
      if seg.chart != nil { bubbles.append(seg.raw) }            // chart bubble (text-free, renders the graph alone)
      else {
        for part in seg.text.components(separatedBy: "\n---") {  // "---" = explicit bubble break from the model
          let p = part.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-")))
          if !p.isEmpty { bubbles.append(p) }
        }
      }
    }
    if bubbles.isEmpty { bubbles = [body] }
    if bubbles.count > 8 { bubbles = Array(bubbles.prefix(8)) }
    if !chipsLine.isEmpty { bubbles[bubbles.count - 1] += "\n" + chipsLine }
    return bubbles
  }

  func send(_ raw: String) {
    let q = raw.trimmingCharacters(in: .whitespacesAndNewlines); guard !q.isEmpty else { return }
    dismissKeyboard()
    let history = store.transcript()                           // BEFORE appending q (multi-turn coherence)
    let img = pendingImage; pendingImage = nil                 // attach the seeded/picked image to THIS turn only
    store.messages.append(.init(fromUser: true, text: q, imageJPEG: img)); input = ""
    let l = ble.live
    let fallback = RuleCoach.answer(q, recovery: ble.recovery?.recovery, readiness: l.readiness, strain: l.dayStrain,
                                    tsb: l.tsb, sleepDebt: l.sleepDebt, topImpact: ble.behaviorImpacts().first)
    store.save()
    if ble.aiEnabled, ble.llmConfig.hasKey {                     // LLM path (opt-in + key) with offline fallback
      let sys = CoachContext.systemPrompt(); let dossier = ble.coachDossier()   // full data + methodology
      let outboundImage = ble.visionPhotoUploadOptIn ? img : nil
      let question = img != nil && outboundImage == nil
        ? q + "\n\n[privacy] Attached image was kept local because AI photo uploads are off in Settings."
        : q
      let cfg = ble.llmConfig
      thinking = true                                            // "…" thinking bubble until the reply lands
      Task { @MainActor in
        let text = ble.fixName((try? await LLMCoach.ask(cfg, system: sys, dossier: dossier, history: history, question: question, jpegBase64: outboundImage)) ?? fallback)
        thinking = false
        if !store.chatVisible {                                  // only ping if they navigated away (else they see it typing)
          Notifier.fire(id: "coachreply-\(store.messages.count)", title: L("Coach replied"),
                        body: String(stripChips(CoachChartParse.segments(text).first(where: { $0.chart == nil })?.text ?? text).prefix(110)),
                        route: "coach")
        }
        await reveal(Self.splitReply(text))                      // type the reply in, bubble by bubble
        store.save()
        if ble.coachMemoryOptIn,
           let learn = await LLMCoach.extractLearning(cfg, exchange: "User: \(q)\nCoach: \(text)") {   // self-improving memory
          ble.addCoachLearning(learn)
        }
      }
    } else {
      // Key saved but consent / "Use AI coach" is off → the offline answer looked like a broken AI. Say why.
      let note = ble.llmConfig.hasKey
        ? "\n\n" + L("(Offline coach: AI is off. In Settings, accept AI data sharing and turn on Use AI coach.)") : ""
      store.messages.append(.init(fromUser: false, text: fallback + note)); store.save()
    }
  }

  /// Reveal a reply like a coach typing: each text bubble types in character-by-character, each chart pops in whole,
  /// with a short beat between bubbles. `typing` holds the partial text of the bubble currently being typed.
  @MainActor func reveal(_ bubbles: [String]) async {
    for b in bubbles {
      if b.hasPrefix("```chart") {                               // charts appear whole
        store.messages.append(.init(fromUser: false, text: b))
        try? await Task.sleep(nanoseconds: 280_000_000)
      } else {
        let chars = Array(b); let step = max(1, chars.count / 100)   // long replies reveal in bigger chunks (~100 frames)
        var i = 0
        while i < chars.count {
          i = min(chars.count, i + step); typing = String(chars[0..<i])
          try? await Task.sleep(nanoseconds: 16_000_000)         // ~60fps
        }
        store.messages.append(.init(fromUser: false, text: b)); typing = ""
        try? await Task.sleep(nanoseconds: 140_000_000)          // beat between bubbles
      }
    }
  }
}

// MARK: - AI-emitted charts (```chart fenced JSON → Swift Charts)

/// One chart the coach can draw from the user's real data. `type` is "line" or "bar".
struct CoachChartSpec: Decodable {
  let type: String?; let title: String?; let unit: String?; let x: [String]?
  let series: [Series]
  struct Series: Decodable { let name: String?; let data: [Double] }
}

/// Three bouncing dots — the coach "is thinking/typing" indicator.
struct TypingDots: View {
  @State private var up = false
  var body: some View {
    HStack(spacing: 5) {
      ForEach(0..<3) { i in
        Circle().fill(Brand.accent.opacity(0.85)).frame(width: 7, height: 7)
          .offset(y: up ? -3 : 3)
          .animation(.easeInOut(duration: 0.4).repeatForever(autoreverses: true).delay(Double(i) * 0.15), value: up)
      }
    }.onAppear { up = true }
  }
}

/// Splits an assistant reply into ordered text / chart segments by parsing ```chart … ``` fences.
enum CoachChartParse {
  struct Segment { let text: String; let chart: CoachChartSpec?; var raw: String = "" }   // raw = original fenced block
  static func segments(_ text: String) -> [Segment] {
    var out: [Segment] = []; var rest = Substring(text)
    while let open = rest.range(of: "```chart") {
      let before = String(rest[rest.startIndex..<open.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !before.isEmpty { out.append(Segment(text: before, chart: nil)) }
      let after = rest[open.upperBound...]
      guard let close = after.range(of: "```") else { rest = after; break }
      let inner = String(after[after.startIndex..<close.lowerBound])
      if let spec = decode(inner) { out.append(Segment(text: "", chart: spec, raw: "```chart" + inner + "```")) }
      rest = after[close.upperBound...]
    }
    let tail = String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
    if !tail.isEmpty { out.append(Segment(text: tail, chart: nil)) }
    return out.isEmpty ? [Segment(text: text, chart: nil)] : out
  }
  static func decode(_ s: String) -> CoachChartSpec? {
    guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}") else { return nil }
    guard let spec = try? JSONDecoder().decode(CoachChartSpec.self, from: Data(s[a...b].utf8)),
          !spec.series.isEmpty, spec.series.contains(where: { !$0.data.isEmpty }) else { return nil }
    return spec
  }
}

struct CoachChartView: View {
  let spec: CoachChartSpec
  private func label(_ i: Int) -> String { (spec.x != nil && i < spec.x!.count) ? spec.x![i] : "\(i + 1)" }
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let t = spec.title, !t.isEmpty {
        Text(t + (spec.unit.map { " (\($0))" } ?? "")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      }
      Chart {
        ForEach(Array(spec.series.enumerated()), id: \.offset) { si, s in
          ForEach(Array(s.data.enumerated()), id: \.offset) { i, v in
            if spec.type == "bar" {
              BarMark(x: .value("x", label(i)), y: .value(s.name ?? "value", v))
                .foregroundStyle(Brand.accent)
            } else {
              LineMark(x: .value("x", label(i)), y: .value("value", v))
                .foregroundStyle(by: .value("series", s.name ?? "s\(si + 1)"))
                .symbol(.circle)
            }
          }
        }
      }
      .chartLegend(spec.series.count > 1 ? .visible : .hidden)
      .frame(height: 170).frame(maxWidth: .infinity)
    }
    .padding(10).background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
  }
}

// MARK: - Today's Journal sheet (opened from the chat toolbar)
// Lives in the chat so logging feels like telling the coach: categorized behaviors (good + bad) → tap to log
// (live `toggleBehavior`) → "What affects you" impacts preview → "Save & tell coach" posts an acknowledgment bubble.
struct JournalSheet: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @Environment(\.dismiss) private var dismiss
  static let cats: [(String, [(String, String)])] = [
    ("Substances", [("caffeine", "Caffeine"), ("caffeine_late", "Caffeine late"), ("alcohol", "Alcohol"), ("nicotine", "Nicotine")]),
    ("Nutrition & hydration", [("late_meal", "Late meal"), ("hydrated", "Hydrated"), ("heavy_dinner", "Heavy dinner"), ("high_sugar", "High sugar")]),
    ("Sleep habits", [("screen_in_bed", "Screen in bed"), ("nap", "Nap"), ("consistent_bedtime", "Consistent bedtime")]),
    ("Wellness", [("magnesium", "Magnesium"), ("sauna", "Sauna"), ("cold_shower", "Cold shower"), ("stretch", "Stretch / mobility")]),
    ("Mind", [("meditated", "Meditated"), ("stress", "Stressful day"), ("outdoors", "Time outdoors")]),
    ("Other", [("travel", "Travel"), ("sick", "Feeling sick")])
  ]
  static let labelOf: [String: String] = Dictionary(uniqueKeysWithValues: cats.flatMap { $0.1 })

  var body: some View {
    let today = Set(ble.behaviorsToday())
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(L("Tap anything that applied today — good or bad. The coach learns what moves your recovery."))
            .font(.caption).foregroundStyle(.secondary)
          ForEach(JournalSheet.cats, id: \.0) { cat in
            VStack(alignment: .leading, spacing: 8) {
              Text(L(cat.0).uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(Brand.accent)
              LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8, alignment: .leading)], spacing: 8) {
                ForEach(cat.1, id: \.0) { b in chip(b.0, b.1, today.contains(b.0)) }
              }
              // phase 2 — amount picker, only for logged behaviors that carry a level
              ForEach(cat.1.filter { today.contains($0.0) && BehaviorLevels.hasLevels($0.0) }, id: \.0) { b in
                levelRow(b.0, b.1)
              }
            }
          }
          impactsPreview()
        }.padding()
      }
      .navigationTitle(L("Today's journal"))
      .brandCanvas()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button(L("Close")) { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button(L("Save & tell coach")) { saveAndTell() }.fontWeight(.semibold) }
      }
    }
  }

  func chip(_ key: String, _ label: String, _ on: Bool) -> some View {
    Button { ble.toggleBehavior(key) } label: {
      HStack(spacing: 5) {
        if on { Image(systemName: "checkmark").font(.caption2.weight(.bold)) }
        Text(L(label)).font(.caption).lineLimit(1)
        Spacer(minLength: 0)
      }.padding(.horizontal, 11).padding(.vertical, 8)
        .background(on ? Brand.accent.opacity(0.20) : Color.white.opacity(0.05), in: Capsule())
        .overlay(Capsule().strokeBorder(on ? Brand.accent : Brand.hairline, lineWidth: on ? 1.5 : 1))
        .foregroundStyle(on ? Brand.accent : Color.secondary)
    }.buttonStyle(.plain)
  }

  // phase 2 — compact amount selector (e.g. Alcohol → 1–2 / 3–4 / 5+); writes via setBehaviorLevel.
  @ViewBuilder func levelRow(_ key: String, _ label: String) -> some View {
    let labels = BehaviorLevels.scale[key] ?? []
    let cur = ble.behaviorLevelToday(key) ?? 1
    HStack(spacing: 8) {
      Text(L(label)).font(.caption2).foregroundStyle(.secondary).frame(width: 72, alignment: .leading).lineLimit(1)
      HStack(spacing: 6) {
        ForEach(Array(labels.enumerated()), id: \.offset) { idx, lab in
          let lv = idx + 1; let on = lv == cur
          Button { ble.setBehaviorLevel(key, lv) } label: {
            Text(L(lab)).font(.caption2.weight(on ? .semibold : .regular))
              .padding(.horizontal, 9).padding(.vertical, 4)
              .background(on ? Brand.accent.opacity(0.22) : Color.white.opacity(0.04), in: Capsule())
              .overlay(Capsule().strokeBorder(on ? Brand.accent : Brand.hairline, lineWidth: on ? 1.3 : 1))
              .foregroundStyle(on ? Brand.accent : Color.secondary)
          }.buttonStyle(.plain)
        }
      }
      Spacer(minLength: 0)
    }.padding(.leading, 2)
  }

  @ViewBuilder func impactsPreview() -> some View {
    let impacts = ble.behaviorImpacts().filter { abs($0.d) >= 0.2 }.sorted { abs($0.d) > abs($1.d) }.prefix(4)
    VStack(alignment: .leading, spacing: 8) {
      Text(L("What affects you").uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
      if impacts.isEmpty {
        Text(L("Log daily for a few days — the coach will show which habits affect your recovery.")).font(.caption2).foregroundStyle(.tertiary)
      } else {
        ForEach(Array(impacts), id: \.behavior) { im in
          HStack {
            Text(L(JournalSheet.labelOf[im.behavior] ?? im.behavior)).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(im.label).font(.caption2.weight(.semibold)).foregroundStyle(im.d >= 0 ? Brand.high : Brand.low)
          }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
      .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Brand.hairline))
  }

  func saveAndTell() {
    let logged = ble.behaviorsToday()
    let labels = logged.compactMap { key -> String? in
      guard let base = JournalSheet.labelOf[key] else { return nil }
      if let lv = ble.behaviorLevelToday(key), let lbl = BehaviorLevels.label(key, lv) {
        return "\(L(base)) (\(L(lbl)))"
      }
      return L(base)
    }
    let msg = labels.isEmpty
      ? L("Journal cleared for today — nothing logged.")
      : String(format: L("Noted — logged %@ for today. I'll factor it into your recovery."), labels.joined(separator: ", "))
    ChatStore.shared.messages.append(.init(fromUser: false, text: msg))
    ChatStore.shared.save()
    dismiss()
  }
}
