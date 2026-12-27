#pragma once

#include <string>

namespace ff {

// Small CommonMark-ish converter for document previews: ATX headings,
// fenced code blocks, inline code, bold/italic, links, images,
// blockquotes, unordered/ordered lists, horizontal rules, paragraphs.
// Returns an HTML fragment (no <html>/<body> wrapper).
std::string markdownToHtml(const std::string& markdown);

}  // namespace ff
