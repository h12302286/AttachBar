import Foundation
import Testing
@testable import AttachBarCore

@Suite struct LinkSuggestTests {
    let uni = "alex.m.berger@stud.uni.example", nordwerk = "alex@nordwerk.example"
    var own: [LinkSuggest.Candidate] {
        LinkSuggest.links(inHTML: "<div>Alex Berger<br>Bachelorstudent<br><a href=\"https://www.linkedin.com/in/alex-m-berger/\">LinkedIn</a></div>", account: uni)
        + LinkSuggest.links(inHTML: "<a href=\"tel:+49\">Tel</a> <a href=\"mailto:m@x\">m</a> LinkedIn: <a href=\"http://linkedin.com/in/alex-berger-nordwerk/\" style=\"x\">Alex\n Berger</a>", account: nordwerk)
    }

    @Test func extractsOnlyWebLinks() {
        #expect(own.map(\.url) == ["https://www.linkedin.com/in/alex-m-berger/", "http://linkedin.com/in/alex-berger-nordwerk/"])
        #expect(own[1].title == "Alex Berger")
    }

    @Test func emptyFieldGetsLinkOfSendingAccount() {
        let s = LinkSuggest.suggest(display: "LinkedIn", typed: "", account: uni, candidates: own)
        #expect(s?.url == "https://www.linkedin.com/in/alex-m-berger/")
        #expect(s?.replaceAll == false)
        let m = LinkSuggest.suggest(display: "LinkedIn", typed: "", account: nordwerk, candidates: own)
        #expect(m?.url == "http://linkedin.com/in/alex-berger-nordwerk/")
    }

    @Test func completesTypedPrefixInSameSpelling() {
        let s = LinkSuggest.suggest(display: "LinkedIn", typed: "linkedin.com/in/", account: uni, candidates: own)
        #expect(s?.text == "alex-m-berger/")
        #expect(s?.replaceAll == false)
    }

    @Test func fixesWrongPathForSameProfile() {
        let s = LinkSuggest.suggest(display: "LinkedIn", typed: "linkedin.com/alex-m-berger/", account: uni, candidates: own)
        #expect(s?.replaceAll == true)
        #expect(s?.text == "https://www.linkedin.com/in/alex-m-berger/")
    }

    @Test func nothingWithoutReference() {
        #expect(LinkSuggest.suggest(display: "Anmeldeseite", typed: "", account: uni, candidates: own) == nil)
        #expect(LinkSuggest.suggest(display: "LinkedIn", typed: "github.com/", account: uni, candidates: own) == nil)
        let mem = [LinkSuggest.Candidate(url: "https://luma.com/d3mo2026", title: "Prototypes of Tomorrow · Luma")]
        #expect(LinkSuggest.suggest(display: "Anmeldung Prototypes", typed: "", account: nil, candidates: own + mem)?.url == "https://luma.com/d3mo2026")
    }

    @Test func linkFieldLabels() {
        #expect(LinkSuggest.isLinkField(label: "Web address (URL):"))
        #expect(LinkSuggest.isLinkField(label: "Adresse:"))
        #expect(!LinkSuggest.isLinkField(label: "Display as:"))
        #expect(!LinkSuggest.isLinkField(label: "E-Mail-Adresse"))
        #expect(!LinkSuggest.isLinkField(label: "Search"))
    }

    @Test func rememberedSiteFromDisplayAndTyped() {
        let mem = [
            LinkSuggest.Candidate(url: "https://luma.com/d3mo2026", title: "Apéro, Live-Demo der Mikro-Drohne von Kestrol · Luma"),
            LinkSuggest.Candidate(url: "https://kestrol.example/", title: "Kestrol - Mosquito killing micro-drone"),
            LinkSuggest.Candidate(url: "https://kestrol.example/team", title: "Team · Kestrol"),
        ]
        let s = LinkSuggest.suggest(display: "Kestrol's", typed: "kestr", account: nordwerk, candidates: own + mem)
        #expect(s?.url == "https://kestrol.example/")
        #expect(s?.text == "ol.example/")
        #expect(LinkSuggest.suggest(display: "Kestrol's", typed: "", account: nordwerk, candidates: own + mem)?.url == "https://kestrol.example/")
        // Nur zwei getippte Zeichen ohne passenden Anzeigetext: nichts
        #expect(LinkSuggest.suggest(display: "", typed: "ke", account: nil, candidates: mem) == nil)
        #expect(LinkSuggest.suggest(display: "", typed: "kest", account: nil, candidates: mem)?.url == "https://kestrol.example/")
    }

    @Test func selfLinkedBeatsMerelySeen() {
        let seen = LinkSuggest.Candidate(url: "https://www.bayseven.example/", title: "Bay Seven Capital")
        let used = LinkSuggest.Candidate(url: "https://www.bayseven.example/portfolio", title: "Bay Seven", uses: 2)
        #expect(LinkSuggest.suggest(display: "Bay Seven", typed: "", account: nil, candidates: [seen, used])?.url == "https://www.bayseven.example/portfolio")
    }

    @Test func sentLinksSkipQuoteAndSignature() {
        let sig = "<div>Alex Berger<br>LinkedIn: <a href=\"http://linkedin.com/in/alex-berger-nordwerk/\">Alex Berger</a></div>"
        let html = "<p>Demo of <a href=\"https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fkestrol.example%2F&amp;data=x\">Kestrol's</a> drone, "
            + "<a href=\"https://novalytics.example\">novalytics</a></p>" + sig
            + "<div id=\"appendonsend\"></div><hr><div id=\"divRplyFwdMsg\"><a href=\"https://other.example.com\">theirs</a></div>"
        let list = LinkSuggest.sentLinks(inHTML: html, account: nordwerk, signature: sig, at: Date())
        #expect(list.map(\.url) == ["https://kestrol.example/", "https://novalytics.example"])
        #expect(list[0].title == "Kestrol's")
        let merged = LinkSuggest.merge(list + list)
        #expect(merged.count == 2 && merged[0].uses == 2)
        #expect(LinkSuggest.suggest(display: "Kestrol's", typed: "", account: nordwerk, candidates: own + merged)?.label == "Already linked")
    }

    @Test func unwrapsRedirectsAndSkipsNonWeb() {
        let html = "<a href=\"https://urlwatch.com/urlwatch?b=aHR0cHM6Ly9rZXN0cm9sLmV4YW1wbGUv\">T</a> <a href=\"http://tel.:+49 163\">Tel</a> <a href=\"https://x.com\">Daniel&nbsp;Decker</a>"
        let list = LinkSuggest.links(inHTML: html, account: "")
        #expect(list.map(\.url) == ["https://kestrol.example/", "https://x.com"])
        #expect(list[1].title == "Daniel Decker")
    }

    @Test func brokenSignatureLinkIsFixedFromEarlierMails() {
        let sig = "<div>Alex Berger<br><a href=\"http://linkedin.com/alex-m-berger/\">LinkedIn</a></div>"
        let ownLinks = LinkSuggest.links(inHTML: sig, account: uni)
        let used = [LinkSuggest.Candidate(url: "http://linkedin.com/in/alex-m-berger/", title: "Linkedin", account: uni, uses: 34)]
        let fx = LinkSuggest.fixes(own: ownLinks, used: used)
        #expect(fx == ["http://linkedin.com/alex-m-berger/": "http://linkedin.com/in/alex-m-berger/"])
        #expect(LinkSuggest.apply(fx, toHTML: sig).contains("href=\"http://linkedin.com/in/alex-m-berger/\""))
        // Seltene Abweichung ändert nichts
        #expect(LinkSuggest.fixes(own: ownLinks, used: [LinkSuggest.Candidate(url: "http://linkedin.com/in/alex-m-berger/", title: "", uses: 1)]).isEmpty)
    }
}
