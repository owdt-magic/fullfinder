#include "core/MarkdownToHtml.h"

#include <regex>
#include <sstream>
#include <vector>

namespace ff {

static std::string escapeHtml(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (char c : s) {
        switch (c) {
            case '&': out += "&amp;"; break;
            case '<': out += "&lt;"; break;
            case '>': out += "&gt;"; break;
            default: out += c;
        }
    }
    return out;
}

// Inline markup on an already-HTML-escaped line.
static std::string renderInline(const std::string& escaped) {
    static const std::regex codeRe("`([^`]+)`");
    static const std::regex imgRe("!\\[([^\\]]*)\\]\\(([^)\\s]+)\\)");
    static const std::regex linkRe("\\[([^\\]]+)\\]\\(([^)\\s]+)\\)");
    static const std::regex boldRe("\\*\\*([^*]+)\\*\\*|__([^_]+)__");
    static const std::regex italicRe("\\*([^*]+)\\*");
    static const std::regex strikeRe("~~([^~]+)~~");

    std::string s = escaped;
    s = std::regex_replace(s, codeRe, "<code>$1</code>");
    s = std::regex_replace(s, imgRe, "<img alt=\"$1\" src=\"$2\">");
    s = std::regex_replace(s, linkRe, "<a href=\"$2\">$1</a>");
    s = std::regex_replace(s, boldRe, "<strong>$1$2</strong>");
    s = std::regex_replace(s, italicRe, "<em>$1</em>");
    s = std::regex_replace(s, strikeRe, "<del>$1</del>");
    return s;
}

static bool isHorizontalRule(const std::string& t) {
    if (t.size() < 3) return false;
    char c = t[0];
    if (c != '-' && c != '*' && c != '_') return false;
    for (char x : t) {
        if (x != c && x != ' ') return false;
    }
    return true;
}

static std::string trimRight(std::string s) {
    while (!s.empty() && (s.back() == '\r' || s.back() == ' ' || s.back() == '\t')) s.pop_back();
    return s;
}

std::string markdownToHtml(const std::string& markdown) {
    std::ostringstream out;
    std::istringstream in(markdown);
    std::string rawLine;

    bool inCode = false;
    bool inPara = false;
    bool inQuote = false;
    std::string listTag;  // "", "ul" or "ol"

    auto closePara = [&] {
        if (inPara) { out << "</p>\n"; inPara = false; }
    };
    auto closeList = [&] {
        if (!listTag.empty()) { out << "</" << listTag << ">\n"; listTag.clear(); }
    };
    auto closeQuote = [&] {
        if (inQuote) { out << "</blockquote>\n"; inQuote = false; }
    };
    auto closeBlocks = [&] { closePara(); closeList(); closeQuote(); };

    while (std::getline(in, rawLine)) {
        std::string line = trimRight(rawLine);

        if (line.rfind("```", 0) == 0) {
            closeBlocks();
            if (!inCode) {
                out << "<pre><code>";
                inCode = true;
            } else {
                out << "</code></pre>\n";
                inCode = false;
            }
            continue;
        }
        if (inCode) {
            out << escapeHtml(line) << "\n";
            continue;
        }

        // Leading-space-trimmed view for block detection.
        size_t indent = line.find_first_not_of(' ');
        std::string t = (indent == std::string::npos) ? "" : line.substr(indent);

        if (t.empty()) {
            closeBlocks();
            continue;
        }
        if (isHorizontalRule(t)) {
            closeBlocks();
            out << "<hr>\n";
            continue;
        }

        // ATX heading.
        if (t[0] == '#') {
            size_t level = 0;
            while (level < t.size() && t[level] == '#' && level < 6) ++level;
            if (level < t.size() && t[level] == ' ') {
                closeBlocks();
                std::string text = t.substr(level + 1);
                out << "<h" << level << ">" << renderInline(escapeHtml(text))
                    << "</h" << level << ">\n";
                continue;
            }
        }

        // Blockquote.
        if (t[0] == '>') {
            closePara();
            closeList();
            if (!inQuote) { out << "<blockquote>\n"; inQuote = true; }
            std::string text = t.substr(t.size() > 1 && t[1] == ' ' ? 2 : 1);
            out << renderInline(escapeHtml(text)) << "<br>\n";
            continue;
        }

        // Unordered list item.
        if (t.size() > 1 && (t[0] == '-' || t[0] == '*' || t[0] == '+') && t[1] == ' ') {
            closePara();
            closeQuote();
            if (listTag != "ul") { closeList(); out << "<ul>\n"; listTag = "ul"; }
            out << "<li>" << renderInline(escapeHtml(t.substr(2))) << "</li>\n";
            continue;
        }

        // Ordered list item.
        {
            size_t d = 0;
            while (d < t.size() && isdigit((unsigned char)t[d])) ++d;
            if (d > 0 && d + 1 < t.size() && t[d] == '.' && t[d + 1] == ' ') {
                closePara();
                closeQuote();
                if (listTag != "ol") { closeList(); out << "<ol>\n"; listTag = "ol"; }
                out << "<li>" << renderInline(escapeHtml(t.substr(d + 2))) << "</li>\n";
                continue;
            }
        }

        // Paragraph text.
        closeList();
        closeQuote();
        if (!inPara) { out << "<p>"; inPara = true; }
        else out << "\n";
        out << renderInline(escapeHtml(t));
    }

    if (inCode) out << "</code></pre>\n";
    closePara();
    closeList();
    closeQuote();
    return out.str();
}

}  // namespace ff
