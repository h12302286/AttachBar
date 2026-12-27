import Foundation

/// Englische Wörter, die im Deutschen ständig fallen. Der Erkenner bekommt sie als Hinweis, sonst hört er
/// "Boarding" statt "Onboarding". Höchstens hundert Hinweise wirken, deshalb kurz halten.
public enum SpeechVocabulary {
    public static let english = [
        "Follow-up", "Pitch Deck", "Term Sheet", "Cap Table", "Due Diligence", "Deal Flow", "Use Case", "Business Model", "Business Case",
        "Onboarding", "Feedback", "Deadline", "Meeting", "Call", "Workflow", "Backend", "Frontend", "Feature", "Release", "Update", "Roadmap",
        "Landing Page", "Leads", "Sales", "Marketing", "Content", "Community", "Event", "Location", "Newsletter", "Post", "Story", "Reminder",
        "Commit", "Branch", "Pull Request", "Prompt", "Claude", "ChatGPT", "Gemini", "GitHub", "WhatsApp", "LinkedIn", "Slack", "Notion", "Startup",
        "Founder", "Investor", "Venture Capital", "Fundraising", "Track Record", "Traction", "Churn", "Revenue", "Runway", "Burn Rate",
        "Go-to-Market", "Pipeline", "Dashboard", "Screenshot", "Link", "Download", "Upload", "Login", "Tool", "Bug", "Button", "Shortcut",
        "Side Event", "Spin-out", "Demo Day", "Portfolio", "Exit", "Lead Investor", "Team", "Setup", "Kickoff", "Sync", "Weekly", "To-do",
    ]
    /// Eigene Wörter zuerst, dann die üblichen, zusammen höchstens so viele.
    public static func hints(own: [String], max: Int = 100) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for w in own + english where seen.insert(w.lowercased()).inserted { out.append(w) }
        return Array(out.prefix(max))
    }
}
