import Foundation
import AttachBarCore

/// Demo mode (`AttachBar --demo`): the Message Center shows invented conversations and canned suggestions.
/// Nothing is read from the Mac, nothing is sent, nothing is remembered. For screenshots and trying the app out.
enum DemoData {
    static let isOn = CommandLine.arguments.contains("--demo")

    private static func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60) }

    private static func msg(_ id: String, _ sender: String, _ text: String, _ minutesAgo: Double) -> InboxMessage {
        InboxMessage(id: id, sender: sender, text: text, date: ago(minutesAgo), isFromMe: sender.isEmpty)
    }

    static let conversations: [Conversation] = [
        Conversation(
            channel: .mail, chatID: "demo|mail|priya", name: "Priya Nair", isGroup: false, handle: "priya@northwind.example",
            messages: [
                msg("p1", "", "Hi Priya, thanks again for the intro call last week. Happy to continue the conversation.", 60 * 26),
                msg("p2", "Priya Nair", "Hi Alex,\n\ngreat talking last week! Our partners would love a 30 minute follow-up to go through the numbers. Would Thursday or Friday afternoon work for you?\n\nBest,\nPriya", 42),
            ],
            ownHistory: ["Hi Priya, thanks again for the intro call last week. Happy to continue the conversation.",
                         "Sounds great, talk soon!\n\nBest,\nAlex"],
            subject: "Follow-up: partner meeting", account: "alex@example.com"),
        Conversation(
            channel: .whatsapp, chatID: "demo|wa|lena", name: "Lena", isGroup: false, handle: "",
            messages: [
                msg("l1", "", "bin gleich da", 60 * 3),
                msg("l2", "Lena", "hast du heute abend zeit? würd gern noch kurz die präsi durchgehen", 18),
                msg("l3", "Lena", "und kannst du mir die folien von gestern schicken?", 17),
            ],
            ownHistory: ["bin gleich da", "jo passt", "klar mach ich", "haha ja"]),
        Conversation(
            channel: .imessage, chatID: "demo|im|family", name: "Family", isGroup: true, handle: "",
            messages: [
                msg("f1", "Mum", "Who is coming for lunch on Sunday? 🍝", 95),
                msg("f2", "Ben", "I'm in!", 80),
            ],
            ownHistory: ["Love you all ❤️", "See you soon!"], others: ["Mum", "Ben"]),
        Conversation(
            channel: .mail, chatID: "demo|mail|weber", name: "Dr. Thomas Weber", isGroup: false, handle: "t.weber@kanzlei-weber.example",
            messages: [
                msg("w1", "Dr. Thomas Weber", "Sehr geehrter Herr Berger,\n\nanbei der überarbeitete Vertragsentwurf. Könnten Sie mir bis Ende der Woche kurz Rückmeldung geben, ob die Änderungen in Abschnitt 4 so passen?\n\nMit freundlichen Grüßen\nThomas Weber", 60 * 5),
            ],
            ownHistory: ["Sehr geehrter Herr Dr. Weber,\n\nvielen Dank für Ihre Nachricht.\n\nMit freundlichen Grüßen\nAlex Berger"],
            subject: "Vertragsentwurf v3", account: "alex@example.com"),
        Conversation(
            channel: .whatsapp, chatID: "demo|wa|climbing", name: "Climbing Crew", isGroup: true, handle: "",
            messages: [
                msg("c1", "Jonas", "Boulderhalle morgen 19 Uhr?", 60 * 9),
                msg("c2", "Mia", "bin dabei 💪", 60 * 8),
            ],
            ownHistory: ["bin dabei", "heute leider nicht"], others: ["Jonas", "Mia", "Sam"]),
        Conversation(
            channel: .mail, chatID: "demo|mail|sam", name: "Sam Okafor", isGroup: false, handle: "sam@brightlabs.example",
            messages: [
                msg("s1", "Sam Okafor", "Hey Alex, could you send me the link to the pitch deck and Jordan's email? Want to loop them in before Monday.", 60 * 30),
            ],
            ownHistory: ["Hey Sam, sure thing!", "Cheers, Alex"],
            subject: "Deck + intro", account: "alex@example.com"),
    ]

    /// Eigene Mails ohne Antwort.
    static let waiting: [Conversation] = [FollowUp.conversation(
        .init(id: "f1", thread: "f1", subject: "Quote for the new website", text: "Hi Sam,\n\ncould you send me the updated quote for the website, with the shop included?\n\nBest,\nAlex",
              account: "alex@example.com", to: [("Sam Porter", "sam@porterstudio.example")], date: ago(60 * 24 * 5)),
        source: "demo", own: ["Hi Sam,\n\nthanks for the first draft, looks great.\n\nBest,\nAlex"], general: false)]

    static let written: [InboxPrompt.Suggestion] = [
        .init(label: "Written out", text: "Hi Priya,\n\nThursday works for me, but only from 3 pm. Could you send me the numbers beforehand so I can take a look?\n\nBest,\nAlex"),
        .init(label: "Shorter", text: "Hi Priya,\n\nThursday from 3 pm works. Could you send the numbers before?\n\nBest,\nAlex"),
    ]

    static let suggestions: [String: [InboxPrompt.Suggestion]] = [
        "demo|mail|priya": [
            .init(label: "Thursday 3 pm", text: "Hi Priya,\n\nthanks, happy to! Thursday works well for me, I'm free from 3 pm. Shall I send an invite?\n\nBest,\nAlex"),
            .init(label: "Offer both", text: "Hi Priya,\n\ngreat to hear! I could do Thursday from 3 pm or Friday between 2 and 4 pm. Whatever suits your partners best.\n\nBest,\nAlex"),
            .init(label: "Next week", text: "Hi Priya,\n\nthanks for following up! This week is packed on my side. Could we do Tuesday or Wednesday next week instead?\n\nBest,\nAlex"),
        ],
        "demo|wa|lena": [
            .init(label: "Ja, ab 19", text: "klar, ab 19 uhr hab ich zeit. folien schick ich dir gleich"),
            .init(label: "Nur kurz", text: "heute nur kurz, hab um 20 uhr noch nen call. folien kommen gleich"),
            .init(label: "Morgen", text: "heute klappt leider nicht, morgen nachmittag? folien schick ich dir jetzt"),
        ],
        "demo|im|family": [
            .init(label: "I'm in", text: "Count me in! Should I bring dessert? 🍰"),
            .init(label: "Late", text: "I'll be there, but probably 30 minutes late. Start without me!"),
            .init(label: "Can't", text: "Sadly I can't make it this Sunday 😔 Next time for sure!"),
        ],
        "demo|mail|weber": [
            .init(label: "Bis Freitag", text: "Sehr geehrter Herr Dr. Weber,\n\nvielen Dank für den überarbeiteten Entwurf. Ich sehe mir Abschnitt 4 an und melde mich bis Freitag bei Ihnen.\n\nMit freundlichen Grüßen\nAlex Berger"),
            .init(label: "Passt so", text: "Sehr geehrter Herr Dr. Weber,\n\nvielen Dank. Die Änderungen in Abschnitt 4 passen für mich so.\n\nMit freundlichen Grüßen\nAlex Berger"),
            .init(label: "Rückfrage", text: "Sehr geehrter Herr Dr. Weber,\n\nvielen Dank für den Entwurf. Zu Abschnitt 4 hätte ich eine kurze Rückfrage: Hätten Sie morgen Vormittag 15 Minuten für ein Telefonat?\n\nMit freundlichen Grüßen\nAlex Berger"),
        ],
        "demo|wa|climbing": [
            .init(label: "Dabei", text: "bin auch dabei 🙌"),
            .init(label: "Später", text: "komme etwas später, so 19:30"),
            .init(label: "Diesmal nicht", text: "morgen leider nicht, viel spaß euch!"),
        ],
        "demo|mail|sam": [
            .init(label: "Both", text: "Hey Sam,\n\nhere you go:\nDeck: https://example.com/deck\nJordan: jordan@lumen.example\n\nCheers,\nAlex"),
            .init(label: "Intro", text: "Hey Sam,\n\nhappy to! I'll send the deck and introduce you to Jordan in a separate mail later today.\n\nCheers,\nAlex"),
            .init(label: "After call", text: "Hey Sam,\n\nsure, let me update the deck first. You'll have both by Friday.\n\nCheers,\nAlex"),
        ],
    ]
}
