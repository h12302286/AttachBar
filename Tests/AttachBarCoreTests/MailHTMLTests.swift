import Foundation
import Testing
@testable import AttachBarCore

@Suite struct MailHTMLTests {
    let sent = """
    <div style="font-size: 12pt; color: rgb(0, 0, 0);">Would be good to meet you there.</div>
    <div style="color: rgb(0, 0, 0);">Best</div>
    <div style="font-size: 11pt;"><span style="color: rgb(0, 0, 0); background-color: rgb(255, 255, 255);">Alex Berger</span><span style="color: rgb(153, 153, 153);"> / Analyst</span></div>
    <div style="color: rgb(153, 153, 153);"><span>Tel.: </span><a href="tel:+4912345" data-outlook-id="abc" title="tel:+4912345">+49 12345</a> | Email: <a href="mailto: a@b.example">a@b.example</a> | LinkedIn: <a href="http://linkedin.com/in/x/" data-auth="NotApplicable">Alex
     Berger</a></div>
    <div><br></div>
    <div>PS: something else</div>
    """

    @Test func extractsSignatureBlock() throws {
        let sig = try #require(MailHTML.signature(fromHTML: sent, name: "Alex Berger"))
        #expect(sig.hasPrefix("<div style=\"font-size: 11pt;\">"))
        #expect(sig.contains("linkedin.com/in/x/"))
        #expect(sig.contains("rgb(153, 153, 153)"))
        #expect(!sig.contains("PS:"))
        #expect(!sig.contains("Best"))
        #expect(!sig.contains("data-outlook-id"))
        #expect(!sig.contains("background-color"))
        #expect(sig.contains("mailto:a@b.example"))
    }

    @Test func dropsClosingInsideSignatureBlock() throws {
        let h = "<div>Danke</div><div style=\"x\">\nVielen Dank und viele Grüße<br>\nAlex Berger<br>\nBachelorstudent<br>\n<a href=\"https://www.linkedin.com/in/y/\">li</a></div>"
        let sig = try #require(MailHTML.signature(fromHTML: h, name: "Alex Berger"))
        #expect(!sig.contains("Vielen Dank"))
        #expect(sig.hasPrefix("<div style=\"x\">"))
        #expect(sig.contains("Alex Berger<br>"))
    }

    @Test func noSignatureWithoutContacts() {
        #expect(MailHTML.signature(fromHTML: "<div>Liebe Grüße</div><div>Alex Berger</div>", name: "Alex Berger") == nil)
    }

    @Test func stripsTypedSignatureKeepsClosing() {
        let t = "Hi Konstantin,\n\nSee you there!\n\nBest\nAlex Berger / Analyst\nTel.: +49 1 | Email: a@b.example | LinkedIn: Alex Berger"
        #expect(MailHTML.stripTypedSignature(t, name: "Alex Berger") == "Hi Konstantin,\n\nSee you there!\n\nBest")
        let t2 = "Hallo Doris,\n\npasst gut.\n\nHerzliche Grüße,\nAlex"
        #expect(MailHTML.stripTypedSignature(t2, name: "Alex Berger") == "Hallo Doris,\n\npasst gut.\n\nHerzliche Grüße,")
        let t3 = "Hallo,\n\nAlex kommt morgen vorbei.\n\nBest"
        #expect(MailHTML.stripTypedSignature(t3, name: "Alex Berger") == t3)
    }

    @Test func bodyEscapesAndLinks() {
        let q = MailHTML.Quoted(fromName: "Weber, Anna", fromAddress: "a@w.example", date: Date(timeIntervalSince1970: 1_800_000_000),
                                to: ["Alex Berger <a@s.example>"], subject: "Re: Thesis", text: "Hi Alex,\nwhat's your timeframe?")
        let html = MailHTML.body("A <b> & https://luma.com/x.", signature: "<div>SIG</div>", quoted: q, language: "en")
        #expect(html.contains("A &lt;b&gt; &amp; <a href=\"https://luma.com/x\">https://luma.com/x</a>."))
        #expect(html.contains("<div>SIG</div>"))
        #expect(html.contains("border-top"))
        #expect(html.contains("<b>From:</b> Weber, Anna &lt;a@w.example&gt;"))
        #expect(html.contains("<b>Subject:</b> Re: Thesis"))
        #expect(!html.contains("schrieb"))
        let de = MailHTML.quoteHeader(q, language: "de", timeZone: TimeZone(identifier: "Europe/Vienna")!)
        #expect(de.contains("<b>Von:</b>") && de.contains("<b>Betreff:</b>") && de.contains(" um "))
    }

    @Test func picksTheRecurringSignature() {
        let real = "<div>Alex Berger<br>Bachelorstudent<br><a href=\"https://www.linkedin.com/in/x/\">LinkedIn</a></div>"
        let odd = "<div>Alex Berger <a href=\"mailto:a@b\">a@b</a> <a href=\"https://uni-my.sharepoint.com/x\">Group 4.pptx</a></div>"
        #expect(MailHTML.pickSignature([odd, real, real]) == real)
        #expect(MailHTML.pickSignature([odd, real]) == real)
        #expect(MailHTML.pickSignature([]) == nil)
    }

    @Test func wrongLinkInOneMailDoesNotWinSignature() {
        let good = "<div>Alex Berger<br><a href=\"http://linkedin.com/in/alex-m-berger/\">LinkedIn</a></div>"
        let bad = "<div>Alex Berger<br><a href=\"http://linkedin.com/alex-m-berger/\">LinkedIn</a></div>"
        #expect(MailHTML.pickSignature([bad, good, good]) == good)
    }
}
