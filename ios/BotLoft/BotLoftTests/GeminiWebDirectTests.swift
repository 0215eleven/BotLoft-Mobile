import XCTest
@testable import BotLoft

final class GeminiWebDirectTests: XCTestCase {

    // MARK: - Cookie Domain Filtering & SAPISIDHASH

    func testCookieDomainFilteringOnlyCapturesGoogleAndGeminiDomains() {
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain("gemini.google.com"))
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain(".google.com"))
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain("accounts.google.com"))
        XCTAssertTrue(GeminiWebDirectAuth.isGeminiWebCookieDomain("content-push.googleapis.com"))

        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain("evilgoogle.com"))
        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain("google.com.evil.org"))
        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain("example.com"))
        XCTAssertFalse(GeminiWebDirectAuth.isGeminiWebCookieDomain(""))

        let future = Date().addingTimeInterval(3600)
        let past = Date().addingTimeInterval(-60)
        let httpCookies: [HTTPCookie] = [
            HTTPCookie(properties: [
                .domain: ".google.com", .path: "/", .name: "SAPISID", .value: "sap_val", .expires: future
            ])!,
            HTTPCookie(properties: [
                .domain: ".google.com", .path: "/", .name: "__Secure-1PSID", .value: "sid_val", .expires: future
            ])!,
            HTTPCookie(properties: [
                .domain: ".google.com", .path: "/", .name: "EXPIRED", .value: "old", .expires: past
            ])!,
            HTTPCookie(properties: [
                .domain: "tracker.example.com", .path: "/", .name: "TRACK", .value: "nope", .expires: future
            ])!
        ]

        let creds = GeminiWebDirectAuth.extractCredentials(from: httpCookies)
        XCTAssertNotNil(creds)
        XCTAssertEqual(creds?.cookies.map(\.name), ["SAPISID", "__Secure-1PSID"])
        XCTAssertTrue(creds?.hasSigningCookie == true)
        XCTAssertTrue(creds?.hasSessionCookie == true)
    }

    func testSapisidAuthHeaderIsDeterministicAndIncludesVariants() {
        let cookies = [
            GeminiWebDirectCookie(name: "SAPISID", value: "abc123", domain: ".google.com"),
            GeminiWebDirectCookie(name: "__Secure-1PAPISID", value: "p1val", domain: ".google.com"),
            GeminiWebDirectCookie(name: "__Secure-3PAPISID", value: "p3val", domain: ".google.com")
        ]
        let header = GeminiWebDirectAuth.buildSapisidAuthHeader(
            cookies: cookies,
            origin: "https://gemini.google.com",
            nowSec: 1_700_000_000
        )
        XCTAssertNotNil(header)
        XCTAssertTrue(header!.contains("SAPISIDHASH 1700000000_"))
        XCTAssertTrue(header!.contains("SAPISID1PHASH 1700000000_"))
        XCTAssertTrue(header!.contains("SAPISID3PHASH 1700000000_"))
    }

    // MARK: - Dynamic Model Discovery (`otAQ7b`) & Header Encoding

    func testParseModelsAndEncodeModelSelectionHeaders() {
        var status: [Any] = Array(repeating: NSNull(), count: 18)
        status[14] = 1000
        let m1: [Any] = [
            "56fdd199312815e2", "Fast", "Fast answers", NSNull(), NSNull(), NSNull(), NSNull(), NSNull(), NSNull(),
            1, "Fast", "Gemini 3 Fast", "Answers quickly", NSNull(), NSNull(), NSNull(), NSNull(), 2
        ]
        let m2: [Any] = [
            "e6fa609c3fa255c0", "Thinking", "Reasoning", NSNull(), NSNull(), NSNull(), NSNull(), NSNull(), NSNull(),
            1, "Thinking", "Gemini 3 Thinking", "Thinks deeply", NSNull(), NSNull(), NSNull(), NSNull(), 3
        ]
        let mDup: [Any] = ["56fdd199312815e2", "Duplicate"]
        status[15] = [m1, m2, mDup] as [Any]
        status[16] = [16]
        status[17] = [Int]()

        let models = GeminiWebDirectProtocol.parseModels(from: status)
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models[0].id, "56fdd199312815e2")
        XCTAssertEqual(models[0].displayName, "Gemini 3 Fast")
        XCTAssertEqual(models[0].capacity, 3)
        XCTAssertEqual(models[0].capacityField, 12)
        XCTAssertEqual(models[0].modelNumber, 2)

        XCTAssertTrue(GeminiWebDirectProtocol.buildModelHeaders(nil).isEmpty)

        let headers12 = GeminiWebDirectProtocol.buildModelHeaders(models[0])
        XCTAssertEqual(
            headers12["x-goog-ext-525001261-jspb"],
            "[1,null,null,null,\"56fdd199312815e2\",null,null,0,[4,5,6,8],null,null,3,null,null,2]"
        )
        XCTAssertEqual(headers12["x-goog-ext-73010989-jspb"], "[0]")
        XCTAssertEqual(headers12["x-goog-ext-73010990-jspb"], "[0,0,0]")

        let cap21 = GeminiWebDirectProtocol.computeCapacity(tierFlags: [21], capabilityFlags: [])
        XCTAssertEqual(cap21.capacity, 1)
        XCTAssertEqual(cap21.capacityField, 13)

        let modelField13 = GeminiWebModelOption(
            id: "e6fa609c3fa255c0",
            displayName: "Gemini 3 Thinking",
            capacity: 2,
            capacityField: 13,
            modelNumber: 3
        )
        let headers13 = GeminiWebDirectProtocol.buildModelHeaders(modelField13)
        XCTAssertEqual(
            headers13["x-goog-ext-525001261-jspb"],
            "[1,null,null,null,\"e6fa609c3fa255c0\",null,null,0,[4,5,6,8],null,null,null,2,null,null,3]"
        )
    }

    // MARK: - Protocol Parsing, Streaming, Thinking & Citations

    func testBootstrapExtractionAndBatchexecuteStreaming() throws {
        let html = """
        <script>WIZ_global_data = {"SNlM0e":"at_tok_123","cfb2h":"boq_assistant-2026","FdrFJe":"99887766","qKIAYe":"feeds/push_ok","Ylro7b":"pctx_xyz","opf0pb":"alice@example.com"};</script>
        <div>Google AI Pro</div>
        """
        let boot = GeminiWebDirectProtocol.extractBootstrap(html: html)
        XCTAssertTrue(boot.signedIn)
        XCTAssertEqual(boot.atToken, "at_tok_123")
        XCTAssertEqual(boot.buildLabel, "boq_assistant-2026")
        XCTAssertEqual(boot.sessionId, "99887766")
        XCTAssertEqual(boot.uploadPushId, "feeds/push_ok")
        XCTAssertEqual(boot.uploadClientPctx, "pctx_xyz")
        XCTAssertEqual(boot.email, "alice@example.com")
        XCTAssertEqual(boot.planDisplayName, "Google AI Pro")

        var cand: [Any] = Array(repeating: NSNull(), count: 39)
        cand[0] = ["c_conv1", "r_turn1", "rc_cand1"]
        cand[1] = ["Hello world"]
        cand[12] = [["Official Docs", "https://example.org/docs"]]
        cand[37] = ["Step 1: verify answer"]

        let innerStr = GeminiWebDirectProtocol.jsonString([cand])!
        let outerRow: [Any] = ["wrb.fr", NSNull(), innerStr]
        let outerStr = GeminiWebDirectProtocol.jsonString([outerRow])!
        let wire = ")]}'\r\n\(outerStr.count)\r\n\(outerStr)\r\n"

        let parser = GeminiWebBatchexecuteParser()
        let split = wire.index(wire.startIndex, offsetBy: 15)
        let events = try parser.push(String(wire[..<split]))
            + parser.push(String(wire[split...]))
            + parser.finish()
        XCTAssertEqual(events.count, 1)

        let acc = GeminiWebStreamAccumulator()
        if case .rpc(_, let payload, _) = events[0] {
            let snap = acc.push(payload)
            XCTAssertEqual(snap?.conversationId, "c_conv1")
            XCTAssertEqual(snap?.responseId, "r_turn1")
            XCTAssertEqual(snap?.candidateId, "rc_cand1")
            XCTAssertEqual(snap?.text, "Hello world")
            XCTAssertEqual(snap?.thought, "Step 1: verify answer")
            XCTAssertEqual(snap?.tools.first?.name, "Thinking")
            XCTAssertEqual(snap?.citations.first?.url, "https://example.org/docs")
            XCTAssertTrue(snap?.renderedTextWithCitations.contains("https://example.org/docs") == true)
        } else {
            XCTFail("Expected rpc event")
        }
    }

    func testDesktopStreamGenerateShapePrefersTextCandidateOverEmptyMetadata() throws {
        // Mirrors protocol_gemini.rs: inner[1] has c_/r_, inner[4][0] has rc_/text.
        let inner: [Any] = [NSNull(), ["c_group", "r_group"], NSNull(), NSNull(),
                            [["rc_group", ["群聊回答"]]]]
        let encoded = try XCTUnwrap(GeminiWebDirectProtocol.jsonString(inner))
        let outer = try XCTUnwrap(GeminiWebDirectProtocol.jsonString([["wrb.fr", NSNull(), encoded]]))
        let parser = GeminiWebBatchexecuteParser()
        let wire = ")]}'\n\(outer.utf8.count)\n\(outer)\n"
        let split = wire.index(wire.startIndex, offsetBy: 17)
        let events = try parser.push(String(wire[..<split])) + parser.push(String(wire[split...])) + parser.finish()
        let acc = GeminiWebStreamAccumulator()
        for event in events {
            if case .rpc(_, let payload, _) = event { _ = acc.push(payload) }
        }
        XCTAssertEqual(acc.snapshot(done: true)?.conversationId, "c_group")
        XCTAssertEqual(acc.snapshot(done: true)?.responseId, "r_group")
        XCTAssertEqual(acc.snapshot(done: true)?.candidateId, "rc_group")
        XCTAssertEqual(acc.snapshot(done: true)?.text, "群聊回答")
        XCTAssertEqual(parser.takeFrameTags(), ["wrb.fr"])
    }

    func testGeminiErrorAndTrailerFramesExposeOnlyKnownTags() throws {
        let outer = try XCTUnwrap(GeminiWebDirectProtocol.jsonString([
            ["er", NSNull(), NSNull(), NSNull(), 1050], ["e", 1, NSNull()]
        ]))
        let parser = GeminiWebBatchexecuteParser()
        let events = try parser.push("\(outer.utf8.count)\n\(outer)\n") + parser.finish()
        XCTAssertEqual(parser.takeFrameTags(), ["er", "e"])
        guard case .error(let code, _, _) = events.first else { return XCTFail("Expected error frame") }
        XCTAssertEqual(code, 1050)
    }

    func testNullPayloadFrameReportsNumericStatusWithoutExposingPayload() throws {
        let outer = try XCTUnwrap(GeminiWebDirectProtocol.jsonString([
            ["wrb.fr", NSNull(), NSNull(), NSNull(), NSNull(), [502]]
        ]))
        let parser = GeminiWebBatchexecuteParser()
        let events = try parser.push("\(outer.utf8.count)\n\(outer)\n") + parser.finish()
        guard case .error(let code, _, _) = events.first else { return XCTFail("Expected error frame") }
        XCTAssertEqual(code, 502)
        XCTAssertEqual(parser.takeFrameTags(), ["wrb.fr"])
    }

    func testEmptyCandidateFramePreservesStatusForDiagnostics() throws {
        let outer = try XCTUnwrap(GeminiWebDirectProtocol.jsonString([
            ["wrb.fr", NSNull(), "[]", NSNull(), NSNull(), [[502]]]
        ]))
        let parser = GeminiWebBatchexecuteParser()
        let events = try parser.push("\(outer.utf8.count)\n\(outer)\n") + parser.finish()
        guard case .rpc(_, let payload, let code) = events.first else { return XCTFail("Expected rpc frame") }
        XCTAssertEqual(code, 502)
        XCTAssertNil(GeminiWebStreamAccumulator().push(payload))
        XCTAssertTrue(GeminiWebDirectError.connectionLost.isRoomRetryable)
        XCTAssertTrue(GeminiWebDirectError.rejectedFrame(502).isRoomRetryable)
        XCTAssertFalse(GeminiWebDirectError.unauthorized("expired").isRoomRetryable)
    }

    func testReadbackOnlyConfirmsReplyToLatestExactPrompt() {
        func transcript(_ answer: String, lastUser: String = "[Group Chat] 你在吗") -> GeminiWebConversationTranscript {
            GeminiWebConversationTranscript(conversationId: "c_room", messages: [
                GeminiWebTranscriptMessage(id: "u1", role: "user", text: "old", createdAt: 1),
                GeminiWebTranscriptMessage(id: "rc_old", role: "bot", text: "old answer", createdAt: 2),
                GeminiWebTranscriptMessage(id: "u2", role: "user", text: lastUser, createdAt: 3),
                GeminiWebTranscriptMessage(id: "rc_new", role: "bot", text: answer, createdAt: 4)
            ], lastTurn: GeminiWebTurnCursor(conversationId: "c_room", responseId: "r_new", candidateId: "rc_new"))
        }
        XCTAssertEqual(GeminiWebDirectProtocol.confirmedReply(in: transcript("收到"), prompt: "[Group Chat] 你在吗")?.text, "收到")
        XCTAssertNil(GeminiWebDirectProtocol.confirmedReply(in: transcript("收到"), prompt: "other prompt"))
        XCTAssertNil(GeminiWebDirectProtocol.confirmedReply(in: transcript("i encountered an error doing what you asked. could you try again?"), prompt: "[Group Chat] 你在吗"))
        XCTAssertNil(GeminiWebDirectProtocol.confirmedReply(in: transcript("", lastUser: "old"), prompt: "old"))
    }

    func testGeminiFrameDiagnosticsRedactPayload() async {
        await GeminiWebFrameLog.shared.record(event: .rpc(rpcId: "rpc-secret@example.com", payload: ["cookie": "private-token"], statusCode: 1050), answerLength: 9)
        await GeminiWebFrameLog.shared.recordRequest(promptCharacters: 50, requestBytes: 200,
                                                       hasConversation: true, hasResponse: false, hasCandidate: false)
        let exported = await GeminiWebFrameLog.shared.export()
        XCTAssertTrue(exported.contains("rpc=redacted answer_chars=9 code=1050"))
        XCTAssertTrue(exported.contains("prompt_chars=50 f_req_bytes=200 c=true r=false rc=false"))
        XCTAssertFalse(exported.contains("private-token"))
        XCTAssertFalse(exported.contains("secret@example.com"))
    }

    // MARK: - Two Consecutive Messages Both Match Replies With Cursor Chaining

    func testTwoConsecutiveMessagesInSameSessionBothMatchReplies() throws {
        // Turn 1: fresh conversation -> server returns c_sess1 / r_1 / rc_1
        let turn1Acc = GeminiWebStreamAccumulator()
        let turn1Payload: [Any] = [
            [["c_sess1", "r_1", "rc_1"], ["First reply"]]
        ]
        let snap1 = turn1Acc.push(turn1Payload)
        XCTAssertEqual(snap1?.conversationId, "c_sess1")
        XCTAssertEqual(snap1?.responseId, "r_1")
        XCTAssertEqual(snap1?.candidateId, "rc_1")
        XCTAssertEqual(snap1?.text, "First reply")

        // Turn 2: payload MUST chain cursor from Turn 1 [c_sess1, r_1, rc_1]
        let turn2Req = GeminiWebDirectProtocol.buildStreamGeneratePayload(
            text: "Follow up question",
            conversationId: snap1?.conversationId,
            responseId: snap1?.responseId,
            candidateId: snap1?.candidateId,
            attachments: [GeminiWebUploadedAttachment(uploadedPath: "/contrib_service/ttl_1d/img1", filename: "pic.png")]
        )
        let innerJSON = try XCTUnwrap(turn2Req[1] as? String)
        let innerArr = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(innerJSON.utf8)) as? [Any])
        let cursorTuple = try XCTUnwrap(innerArr[2] as? [Any])
        XCTAssertEqual(cursorTuple[0] as? String, "c_sess1")
        XCTAssertEqual(cursorTuple[1] as? String, "r_1")
        XCTAssertEqual(cursorTuple[2] as? String, "rc_1")

        // Turn 2 stream returns second reply r_2 / rc_2
        let turn2Acc = GeminiWebStreamAccumulator()
        let snap2 = turn2Acc.push([[["c_sess1", "r_2", "rc_2"], ["Second reply"]]])
        XCTAssertEqual(snap2?.conversationId, "c_sess1")
        XCTAssertEqual(snap2?.responseId, "r_2")
        XCTAssertEqual(snap2?.candidateId, "rc_2")
        XCTAssertEqual(snap2?.text, "Second reply")

        // Full history reconcile (hNvQHb returns newest-first) preserves both turns in chronological order
        let cand2: [Any] = ["rc_2", ["Second reply"]]
        let cand1: [Any] = ["rc_1", ["First reply"]]
        let turn2Row: [Any] = [["c_sess1", "r_2"], NSNull(), [["Follow up question"]], [[cand2]], [1700000020, 0]]
        let turn1Row: [Any] = [["c_sess1", "r_1"], NSNull(), [["First prompt"]], [[cand1]], [1700000010, 0]]
        let transcript = GeminiWebDirectProtocol.parseConversation(from: [[turn2Row, turn1Row]], conversationId: "c_sess1")
        XCTAssertEqual(transcript.messages.map { "\($0.role):\($0.text)" }, [
            "user:First prompt",
            "bot:First reply",
            "user:Follow up question",
            "bot:Second reply"
        ])
        XCTAssertEqual(
            transcript.lastTurn,
            GeminiWebTurnCursor(conversationId: "c_sess1", responseId: "r_2", candidateId: "rc_2")
        )
    }

    func testRotateCookiesOutcomeAndMerge() {
        let headers: [AnyHashable: Any] = [
            "Set-Cookie": "__Secure-1PSIDTS=ts_new; Domain=.google.com; Path=/; Secure; HttpOnly, __Secure-3PSIDTS=ts3_new; Domain=.google.com; Path=/; Secure; HttpOnly, NID=other; Domain=.google.com; Path=/"
        ]
        guard case .rotated(let rotated) = GeminiWebDirectAuth.rotateOutcome(statusCode: 200, headerFields: headers) else {
            return XCTFail("Expected rotated cookies")
        }
        XCTAssertEqual(Set(rotated.map(\.name)), ["__Secure-1PSIDTS", "__Secure-3PSIDTS"])
        XCTAssertEqual(rotated.first { $0.name == "__Secure-1PSIDTS" }?.value, "ts_new")

        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 200, headerFields: [:]), .unchanged)
        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 401, headerFields: headers), .authFailed)
        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 403, headerFields: [:]), .authFailed)
        XCTAssertEqual(GeminiWebDirectAuth.rotateOutcome(statusCode: 429, headerFields: [:]), .rateLimited)
        XCTAssertEqual(
            GeminiWebDirectAuth.rotateOutcome(statusCode: 500, headerFields: [:]),
            .transientError("RotateCookies HTTP 500")
        )

        let credentials = GeminiWebDirectCredentials(cookies: [
            GeminiWebDirectCookie(name: "__Secure-1PSID", value: "psid_alpha", domain: ".google.com"),
            GeminiWebDirectCookie(name: "__Secure-1PSIDTS", value: "ts_old", domain: ".google.com"),
            GeminiWebDirectCookie(name: "SAPISID", value: "sap", domain: ".google.com")
        ])
        let updated = GeminiWebDirectAuth.applyingRotatedCookies(rotated, to: credentials)
        let header = updated.cookieHeaderValue(forHost: "accounts.google.com")
        XCTAssertTrue(header.contains("__Secure-1PSIDTS=ts_new"))
        XCTAssertFalse(header.contains("ts_old"))
        XCTAssertTrue(header.contains("__Secure-1PSID=psid_alpha"))
        XCTAssertTrue(header.contains("SAPISID=sap"))

        // A cookie that is not part of rotation is never taken from the response.
        let unrelated = [GeminiWebDirectCookie(name: "SAPISID", value: "replaced", domain: ".google.com")]
        XCTAssertEqual(GeminiWebDirectAuth.applyingRotatedCookies(unrelated, to: credentials), credentials)
    }

    func testRotationSessionKeyFollowsTheSignIn() {
        func credentials(psid: String?) -> GeminiWebDirectCredentials {
            var cookies = [GeminiWebDirectCookie(name: "SAPISID", value: "sap", domain: ".google.com")]
            if let psid {
                cookies.append(GeminiWebDirectCookie(name: "__Secure-1PSID", value: psid, domain: ".google.com"))
            }
            return GeminiWebDirectCredentials(cookies: cookies)
        }
        let alpha = GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: "psid_alpha"))
        XCTAssertNotNil(alpha)
        XCTAssertEqual(alpha, GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: "psid_alpha")))
        XCTAssertNotEqual(alpha, GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: "psid_beta")))
        XCTAssertFalse(alpha?.contains("psid_alpha") ?? true)
        XCTAssertNil(GeminiWebDirectAuth.rotationSessionKey(for: credentials(psid: nil)))
    }

    func testSecondGoogleAccountIsSelectedByPath() {
        let bootstrap = GeminiWebBootstrap(
            signedIn: true,
            atToken: "at",
            buildLabel: "bl",
            sessionId: "sid",
            authUser: nil,
            uploadPushId: nil,
            uploadClientPctx: nil,
            email: nil,
            displayName: nil,
            planDisplayName: nil,
            conversations: [],
            initDataRaw: []
        )
        XCTAssertEqual(GeminiWebDirectProtocol.accountPathPrefix(authUser: "0"), "")
        XCTAssertEqual(GeminiWebDirectProtocol.accountPathPrefix(authUser: "x"), "")
        XCTAssertEqual(GeminiWebDirectProtocol.accountPathPrefix(authUser: "2"), "/u/2")
        XCTAssertEqual(GeminiWebDirectProtocol.appURL(authUser: "1").path, "/u/1/app")

        let stream = GeminiWebDirectProtocol.buildStreamGenerateURL(bootstrap: bootstrap, authUser: "1", requestId: 100_000)
        XCTAssertEqual(stream.path, "/u/1" + GeminiWebDirectProtocol.streamGeneratePath)
        let rpc = GeminiWebDirectProtocol.buildBatchexecuteURL(rpcId: "abc", bootstrap: bootstrap, authUser: "2", requestId: 100_000)
        XCTAssertEqual(rpc.path, "/u/2" + GeminiWebDirectProtocol.batchexecutePath)
        let first = GeminiWebDirectProtocol.buildStreamGenerateURL(bootstrap: bootstrap, authUser: "0", requestId: 100_000)
        XCTAssertEqual(first.path, GeminiWebDirectProtocol.streamGeneratePath)
    }

    func testStockFailureSentencesAreNotTreatedAsAnAnswer() {
        XCTAssertTrue(GeminiWebDirectProtocol.isStockFailureReply(
            "I'm having a hard time fulfilling your request. Can I help you with something else instead?"
        ))
        XCTAssertTrue(GeminiWebDirectProtocol.isStockFailureReply(
            "  I\u{2019}m having a hard time fulfilling your request. Can I help you with something else instead?\n"
        ))
        XCTAssertTrue(GeminiWebDirectProtocol.isStockFailureReply(
            "I encountered an error doing what you asked. Could you try again?"
        ))

        // A real reply that only quotes the sentence is still an answer.
        XCTAssertFalse(GeminiWebDirectProtocol.isStockFailureReply(
            "Gemini said: I encountered an error doing what you asked. Could you try again? That usually passes."
        ))
        XCTAssertFalse(GeminiWebDirectProtocol.isStockFailureReply("大家好！今天想聊点什么？"))
        XCTAssertFalse(GeminiWebDirectProtocol.isStockFailureReply(""))
    }

    func testPlatformIdDecodesGeminiWeb() throws {
        let decoded = try JSONDecoder().decode(PlatformId.self, from: Data("\"gemini-web\"".utf8))
        XCTAssertEqual(decoded, .geminiWeb)
        XCTAssertTrue(decoded.supportsNativeMobileDirect)
    }

    func testMergeHistoryKeepsLocalTurnTheServerHasNotSaved() {
        func m(_ id: String, _ role: String, _ text: String, _ t: Double, _ delivery: String? = nil) -> SyncedMessage {
            SyncedMessage(id: id, botId: "g", accountId: "a", role: role, text: text, createdAt: t, delivery: delivery)
        }
        let server = [m("s1", "user", "hi", 1), m("s2", "bot", "hello", 2)]
        let local = [m("l1", "user", "hi", 1), m("l2", "bot", "hello", 2),
                     m("l3", "user", "next question", 3, "failed"), m("l4", "bot", "partial ans", 4), m("l5", "bot", "", 5)]
        let merged = GeminiWebDirectProtocol.mergeHistory(server: server, local: local)
        XCTAssertEqual(merged.map(\.id), ["s1", "s2", "l3", "l4"])

        let serverWithTurn = server + [m("s3", "user", "next question", 3), m("s4", "bot", "full answer", 4)]
        XCTAssertEqual(GeminiWebDirectProtocol.mergeHistory(server: serverWithTurn, local: local).map(\.id),
                       ["s1", "s2", "s3", "s4"])
        // History can contain the new prompt before it contains the streamed answer.
        let serverWithPrompt = server + [m("s3", "user", "next question", 3)]
        XCTAssertEqual(GeminiWebDirectProtocol.mergeHistory(server: serverWithPrompt, local: local).map(\.id),
                       ["s1", "s2", "s3", "l4"])
        // The last server prompt may be an earlier, identical question.
        let repeated = server + [m("l3", "user", "hi", 10_000, "failed"), m("l4", "bot", "partial", 10_001)]
        XCTAssertEqual(GeminiWebDirectProtocol.mergeHistory(server: server, local: repeated).map(\.id),
                       ["s1", "s2", "l3", "l4"])
        let sameTextWithNoSharedIds = [m("old", "user", "hi", 1), m("oldReply", "bot", "hello", 2),
                                       m("new", "user", "hi", 10_000, "failed"), m("partial", "bot", "partial", 10_001)]
        XCTAssertEqual(GeminiWebDirectProtocol.mergeHistory(server: server, local: sameTextWithNoSharedIds).map(\.id),
                       ["s1", "s2", "new", "partial"])
        XCTAssertEqual(GeminiWebDirectProtocol.mergeHistory(server: server, local: []).map(\.id), ["s1", "s2"])
        // A delivered local turn (e.g. another conversation's list) is never carried over.
        let otherConversation = [m("o1", "user", "unrelated", 9, "sent"), m("o2", "bot", "reply", 10)]
        XCTAssertEqual(GeminiWebDirectProtocol.mergeHistory(server: server, local: otherConversation).map(\.id), ["s1", "s2"])
    }
}
