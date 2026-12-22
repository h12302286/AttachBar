import Foundation
import Testing
@testable import AttachBarCore

@Suite struct LinkAskTests {
    @Test func recognizesLinkRequests() {
        #expect(LinkAsk.parse("link für sommerfest website:") == .init(topic: ["sommerfest"], needsSpace: true))
        #expect(LinkAsk.parse("Hier der Link zur Sommerfest Seite: ") == .init(topic: ["sommerfest"], needsSpace: false))
        #expect(LinkAsk.parse("Danke dir! Website vom Dinner:")?.topic == ["vom", "dinner"])
        #expect(LinkAsk.parse("Teilnehmer:") == nil)            // kein Link-Wort
        #expect(LinkAsk.parse("link für sommerfest website") == nil) // noch kein Doppelpunkt
        #expect(LinkAsk.parse("hier der link:") == nil)          // kein Thema
    }

    @Test func countsLinksAcrossMailsAndDropsTruncatedOnes() {
        let raw = """
        Hallo, hier geht es zur Anmeldung: https://sommerfest.nordwerk.example/sommerfest.
        <a href=3D"https://sommerfest.nordwerk.example/somm=
        erfest">Anmelden</a> https://www.linkedin.com/in/someone/ https://cdn.example.com/logo.png
        https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.org%2Fevent&data=x
        """
        let links = MailLinks.extract(raw)
        #expect(links.contains("https://sommerfest.nordwerk.example/sommerfest"))
        #expect(links.contains("https://example.org/event"))
        #expect(!links.contains { $0.contains("linkedin") || $0.contains("logo.png") })
        #expect(links.filter { $0.contains("sommerfest.nordwerk.example") }.count == 1)

        let d = Date()
        let c = MailLinks.candidates([
            (["https://sommerfest.nordwerk.example/sommerfest"], d), (["https://sommerfest.nordwerk.example/sommerfest"], d),
            (["https://sommerfest.nordwerk.example/sommerfest", "https://www.bank.example"], d), (["https://sommerfest.nordwerk.example/somm"], d),
        ])
        #expect(c.first?.url == "https://sommerfest.nordwerk.example/sommerfest" && c.first?.uses == 3)
        #expect(!c.contains { $0.url.hasSuffix("/somm") })
        let s = LinkSuggest.suggest(display: "sommerfest", typed: "", account: nil, candidates: c)
        #expect(s?.url == "https://sommerfest.nordwerk.example/sommerfest")
    }
}

@Suite struct MIMEPartsTests {
    @Test func decodesBase64AndQuotedPrintableParts() {
        let html = "<p>Zur Anmeldung: <a href=\"https://sommerfest.nordwerk.example/sommerfest\">hier</a> – schön</p>"
        let b64 = Data(html.utf8).base64EncodedString()
        let raw = """
        1234
        Subject: Einladung
        Content-Type: multipart/alternative;
        \tboundary="_000_abc_"

        --_000_abc_
        Content-Type: text/plain; charset="utf-8"
        Content-Transfer-Encoding: quoted-printable

        Zur Anmeldung: https://sommerfest.nordwerk.example/somm=
        erfest sch=C3=B6n
        --_000_abc_
        Content-Type: text/html; charset="utf-8"
        Content-Transfer-Encoding: base64

        \(b64.prefix(40))
        \(b64.dropFirst(40))
        --_000_abc_
        Content-Type: image/png
        Content-Transfer-Encoding: base64

        iVBORw0KGgo=
        --_000_abc_--
        """
        let text = MIMEParts.decode(raw)
        #expect(text.contains("https://sommerfest.nordwerk.example/sommerfest schön"))
        #expect(text.contains("href=\"https://sommerfest.nordwerk.example/sommerfest\""))
        #expect(text.contains("– schön"))
        #expect(MailLinks.extract(raw) == ["https://sommerfest.nordwerk.example/sommerfest"])
    }
}

@Suite struct ChatLinkTests {
    @Test func chatMessageTextCountsAsTitle() {
        let d = Date()
        let c = ChatLinkCandidates.from([
            ("Hier der Link zur Sommerfest Anmeldung: https://tally.so/r/abc123", d),
            ("Fotos vom Abend: https://photos.app.goo.gl/abc https://example.com/x", d),
        ])
        #expect(c.first { $0.url.contains("tally") }?.title == "Hier der Link zur Sommerfest Anmeldung:")
        #expect(c.first { $0.url.contains("photos") }?.title == "")
        // Thema steht nur im Nachrichtentext: trotzdem passend
        #expect(LinkSuggest.suggest(display: "sommerfest", typed: "", account: nil, candidates: c)?.url == "https://tally.so/r/abc123")
        #expect(LinkAsk.sourceLabel(mails: 73, chats: 1) == "From 73 mails · 1 chat message")
        #expect(LinkAsk.sourceLabel(mails: 0, chats: 0) == nil)
    }
}

@Suite struct UnwrapTests {
    @Test func protectionRedirectsGiveTheRealAddress() {
        let tm = "https://cas1-0-urlprotect.trendmicro.com:443/wis/clicktime/v1/query?url=https%3a%2f%2fsommerfest.nordwerk.example%2fsommerfest&umid=b5&auth=f6"
        #expect(LinkSuggest.unwrap(tm) == "https://sommerfest.nordwerk.example/sommerfest")
        #expect(MailLinks.extract("Link: \(tm)") == ["https://sommerfest.nordwerk.example/sommerfest"])
    }
}

@Suite struct LinkNoiseTests {
    @Test func noiseIsMatchedByHost() {
        let links = MailLinks.extract("https://www.dropbox.com/s/abc https://x.com/someone https://de.linkedin.com/in/a https://pineapple.com/menu")
        #expect(links == ["https://www.dropbox.com/s/abc", "https://pineapple.com/menu"])
    }
}
