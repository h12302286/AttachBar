import Foundation
import Testing
@testable import AttachBarCore

struct AddressBookTests {
    let book = AddressBook([
        .init(name: "Niklas Hartung", email: "niklas@novalytics.example", received: 3),
        .init(name: "Becker, Jan", email: "Jan@nordwerk.example", sent: 40, received: 30),
        .init(name: "Jan Müller", email: "jan.mueller@example.com", received: 1),
        .init(name: "", email: "noreply@service.com", received: 99),
        .init(name: "", email: "info@novalytics.example", received: 5),
    ])

    @Test func listLineGetsTheAddress() {
        #expect(book.completion(for: "Hi Sabine,\nhere you have both Emails:\nNiklas Hartung: ")?.text == "niklas@novalytics.example")
        #expect(book.completion(for: "Niklas Hartung:")?.text == " niklas@novalytics.example")
        #expect(book.completion(for: "Jan Becker: ja")?.text == "n@nordwerk.example")
        #expect(book.completion(for: "Jan Becker (")?.text == "jan@nordwerk.example)")
    }

    @Test func firstNameOnlyWhenClear() {
        // Jan: der Kollege, an den man ständig schreibt, schlägt den einmaligen Jan Müller klar
        #expect(book.completion(for: "Jan: ")?.text == "jan@nordwerk.example")
        let even = AddressBook([.init(name: "Anna Roth", email: "anna@a.de", received: 2),
                                .init(name: "Anna Klein", email: "anna@b.de", received: 2)])
        #expect(even.completion(for: "Anna: ") == nil)
        #expect(even.completion(for: "Anna Klein: ")?.text == "anna@b.de")
    }

    @Test func sentencesAskingForTheAddress() {
        #expect(book.completion(for: "Die Mail von Niklas ist ")?.text == "niklas@novalytics.example")
        #expect(book.completion(for: "Niklas' E-Mail-Adresse lautet ")?.text == "niklas@novalytics.example")
        #expect(book.completion(for: "the email of Niklas Hartung is ")?.text == "niklas@novalytics.example")
    }

    @Test func noGuessingElsewhere() {
        #expect(book.completion(for: "Hi Sabine, ") == nil)
        #expect(book.completion(for: "Betreff: ") == nil)
        #expect(book.completion(for: "Info: ") == nil)
        #expect(book.completion(for: "Niklas Hartung: xy") == nil)
        #expect(book.completion(for: "Niklas Hartung: niklas@novalytics.example") == nil)
        #expect(!book.entries.contains { $0.email.hasPrefix("noreply") })
    }

    @Test func learnsFromQuotedMail() {
        let quoted = "From: Sabine <sabine@eventwerk.example>\nDate: Sunday\nTo: Alex Berger <alex@example.com>\nbitte schreib an Max Muster <max@muster.de>"
        let found = AddressBook.scan(quoted)
        #expect(found.contains { $0.name == "Sabine" && $0.email == "sabine@eventwerk.example" })
        #expect(found.contains { $0.name == "Max Muster" && $0.email == "max@muster.de" })
        #expect(AddressBook(found).completion(for: "Sabine: ")?.text == "sabine@eventwerk.example")
    }
}
