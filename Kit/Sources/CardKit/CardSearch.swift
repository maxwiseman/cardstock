import Foundation

/// Use the same Unicode comparison in the browser and the knowledge map.
/// The unit separator keeps words on opposite sides of a card from forming
/// a phrase. Search real tag values, never their JSON punctuation or escapes.
enum CardSearch {
    private static let locale = Locale(identifier: "en_US_POSIX")

    static func contains(_ value: String, _ query: String) -> Bool {
        value.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
            != nil
    }

    private static let prompt = """
        json_extract(CAST(c.payload AS TEXT),'$.front') ||
        coalesce(char(31) || json_extract(CAST(c.payload AS TEXT),'$.category'),'')
        """
    static let promptMatch = "card_contains(\(prompt),?)"

    // Skip the correlated scan entirely when a card has no tags.
    static let cardMatch = """
        card_contains(
            \(prompt) || char(31) || json_extract(CAST(c.payload AS TEXT),'$.back') ||
            CASE WHEN json_array_length(CAST(c.payload AS TEXT),'$.tags') > 0
                 THEN char(31) || (SELECT group_concat(value,char(31))
                                   FROM json_each(json_extract(CAST(c.payload AS TEXT),'$.tags')))
                 ELSE '' END, ?)
        """
}
