// Makes Sources/Suffixes.swift from the Public Suffix List, the list of endings such
// as co.uk or github.io under which unrelated people get their own names.
//
//   curl -sSfo /tmp/psl.dat https://publicsuffix.org/list/public_suffix_list.dat
//   xcrun swift Design/suffixes.swift /tmp/psl.dat [word …] > Sources/Suffixes.swift
//
// Comments are removed and names are written in their A-label form (xn--…), the form
// a browser reports. A rule that contains one of the words given after the file is
// kept as a hash instead of as text, for names this project keeps out of its files;
// the app finds it all the same. Without words every rule is kept as text.
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("suffixes: \(message)\n".utf8))
    exit(1)
}

// The same function as PublicSuffix.hash in Sources/Model.swift.
func hash(_ rule: String) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    for byte in rule.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
    return h
}

// A rule as the app compares it: lower case, and every name label in A-label form.
// Foundation's URL parser does the IDNA conversion; a result that is not plain ASCII
// with the same labels stops the script rather than leaving a rule out.
func aLabels(_ rule: String) -> String {
    var body = Substring(rule.lowercased()), prefix = ""
    if body.hasPrefix("!") { prefix = "!"; body = body.dropFirst() }
    if body.hasPrefix("*.") { prefix += "*."; body = body.dropFirst(2) }
    guard !body.allSatisfy(\.isASCII) else { return prefix + body }
    guard let host = URLComponents(string:"https://" + body)?.url?.host?.lowercased(),
          host.allSatisfy(\.isASCII), !host.contains("*"),
          host.split(separator:".").count == body.split(separator:".").count else {
        fail("cannot write \(rule) in A-label form")
    }
    return prefix + host
}

let arguments = CommandLine.arguments.dropFirst()
guard let path = arguments.first, let text = try? String(contentsOfFile:path,encoding:.utf8) else {
    fail("usage: suffixes.swift public_suffix_list.dat [word …]")
}
let words = arguments.dropFirst().map { $0.lowercased() }
let lines = text.components(separatedBy:"\n")
guard lines.first == "// This Source Code Form is subject to the terms of the Mozilla Public",
      text.contains("// ===BEGIN PRIVATE DOMAINS===") else { fail("\(path) is not the Public Suffix List") }
func marker(_ name: String) -> String {
    let line = lines.first { $0.hasPrefix("// \(name): ") }
    return line.map { String($0.dropFirst(name.count + 5)) } ?? "unknown"
}

var plain: [String] = [], hashed: [UInt64] = [], seen = Set<String>()
for line in lines {
    guard let first = line.split(whereSeparator:{ $0 == " " || $0 == "\t" }).first, !first.hasPrefix("//") else { continue }
    let rule = aLabels(String(first))
    guard seen.insert(rule).inserted else { continue }
    if words.contains(where:{ rule.contains($0) }) { hashed.append(hash(rule)) } else { plain.append(rule) }
}
guard plain.count > 5000 else { fail("only \(plain.count) rules found") }

print("""
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Public Suffix List from https://publicsuffix.org/list/public_suffix_list.dat
// VERSION: \(marker("VERSION"))
// COMMIT: \(marker("COMMIT"))
// Made by Design/suffixes.swift. Do not edit by hand. Comments are removed and names
// are in A-label form. \(plain.count) rules are text, \(hashed.count) are kept as hashes (see the script).
// This is the only file in TouchOTP under this license.

let suffixRules = #\"\"\"
\(plain.joined(separator:"\n"))
\"\"\"#

let suffixRuleHashes = #\"\"\"
\(hashed.map { String(format:"%016llx",$0) }.joined(separator:"\n"))
\"\"\"#
""")
