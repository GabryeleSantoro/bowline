import Testing
@testable import BowlineCore

// MARK: Classifier

@Test(arguments: [
    "ls -la /var/log", "df -h", "cat /etc/hostname", "df -h /var",
    "ls", "  ls   -l  ", "uname -a", "du -sh /var", "echo hello", "ps -A -o pid,comm", "stat -c %s f", "file x",
    "/bin/ls -l", "/usr/bin/grep -c x /etc/os-release",                       // system dirs only, see needsApproval for other paths
    "grep -n 'foo bar' /etc/os-release", "grep \"a b\" /proc/cpuinfo", "'ls' -l",         // quotes are removed like the shell does
    "ls ~", "ls ~/x", "find ~/logs -name x.log -type f -mtime +1",
    "date", "date -u +%Y-%m-%d", "date +\"%Y %m\"", "hostname", "hostname -f", "file -b x",
    "find . -name x -type f", "find -L /var -maxdepth 2 -mtime -7 -size +1M -perm -644 -o -iname y -print0",
    "uname", "uname -sr", "uname -m -n",
    "cat /etc/os-release /proc/meminfo", "head -n 5 /proc/cpuinfo", "tail -3 /etc/os-release", "wc -l x",
])
func classifiesReadOnly(command: String) {
    #expect(ShellPolicy.classify(command) == .readOnly)
}

@Test(arguments: [
    // not on the allowlist
    "rm -rf x", "sudo ls", "lsof", "FOO=1 ls", "'' ls", "command ls",
    // operators, substitution, redirection
    "ls; rm -rf x", "ls `rm x`", "ls $(rm x)", "ls ${IFS}x", "cat a > b", "cat a >> b", "cat < a",
    "ls &", "ls | sh", "ls && ls", "ls || ls", "ps aux | grep x",
    // forbidden characters count even when quoted or escaped
    "ls \"a;b\"", "ls 'a|b'", "ls '$(x)'", "ls \\;", "ls 'unterminated",
    // `$` alone asks: the value is invisible here
    "echo $HOME", "find . $X",
    // zsh/fish/bash expansions that run code or rewrite the line
    "cat =(rm x)", "ls *(e:'rm x':)", "ls (rm x)", "ls !!", "ls #x", "ls ^x",
    // globs and braces expand into words this check never saw
    "ls *.log", "ls ?", "ls [a]", "ls {a,b}", "find . *", "find . {-delete,-print}",
    // find actions, by prefix and after quote removal
    "find . -delete", "find . -exec rm {} +", "find . -execdir rm x", "find . -ok rm x", "find . -okdir rm x",
    "find . -fprint x", "find . -fprint0 x", "find . -fprintf x p", "find . -fls x",
    "find . '-delete'", "find . \"-exec\" rm x", "find . -del''ete", "find . -name x -delete",
    // find primaries are an allowlist: unknown ones ask (NetBSD -rm deletes, BSD -cpio/-ncpio write archives)
    "find . -rm", "find . -cpio out", "find . -ncpio out", "find . -name -foo", "find . -7x",
    // the program must really be the system one
    "./ls", "/tmp/ls", "x/../ls", "/bin/../tmp/ls", "/bin/ls/", "/usr/local/bin/ls",
    // argument checks still apply after the name is normalised
    "/usr/bin/find . -delete", "'find' . -delete", "/bin/date -s x", "/bin/hostname evil",
    // allowlisted programs that can write
    "hostname evil", "hostname -F f", "hostname -b x", "date -s 2020-01-01", "date --set=x", "date --s x",
    "date 0101000025", "date -d yesterday", "date +%s +30", "date -u +%s +30",   // busybox sets the clock from a 2nd operand
    "uname -S newname", "uname -aS", "uname x", "uname --all",                    // illumos `uname -S` sets the nodename
    "file -C -m x", "file -bC", "file --compile", "file --comp",
    // non-ASCII: NBSP is not a separator, a combining mark must not hide `>`
    "ls\u{A0}-l", "ls café", "cat a >\u{301}b",
])
func classifiesNeedsApproval(command: String) {
    #expect(ShellPolicy.classify(command) == .needsApproval)
}

/// Typed into a live shell these are keystrokes or invisible text: \r and Ctrl-O submit the line early,
/// a tab triggers completion (`find . -dele<Tab>` can become `-delete`), and an approval card can't show them.
@Test(arguments: [
    "ls\nrm x", "ls\r", "ls\r\nrm x", "ls\u{2028}rm x", "ls\u{85}rm x",
    "ls\t-l", "ls\trm", "ls\t;rm", "find . -dele\t",
    "ls\u{03}rm x", "ls\u{15}rm x", "ls\u{0F}rm x", "ls\u{1B}[A", "ls\u{7F}", "ls\u{0}", "ls \u{202E}x",
])
func rejectsControlCharacters(command: String) {
    guard case .rejected = ShellPolicy.classify(command) else {
        Issue.record("\(command.debugDescription) was not rejected")
        return
    }
}

@Test(arguments: ["", " ", "   ", "\t", "\n"])
func rejectsEmpty(command: String) {
    #expect(ShellPolicy.classify(command) == .rejected("empty command"))
}

/// Changes nothing, but the output goes to the model provider: reading file contents asks, whatever the path is called.
@Test(arguments: [
    "cat ~/.aws/credentials", "cat .env", "head -n 5 ~/.ssh/id_ed25519", "tail -f x", "cat config.json", "cat credentials",
    "cat ~/.a''ws/credentials", "/bin/cat .env", "cat /var/log/syslog", "cat /etc/passwd", "cat /proc/self/environ",
    // the public files are exact names, and every operand counts
    "cat /etc/os-release .env", "cat /etc/../root/.env", "cat /etc/os-release/../shadow", "cat //etc/os-release",
    "head -n 5 5", "head -n .env /etc/os-release", "tail /etc/os-release .env",
    // BSD getopt stops at the first operand: a later "flag" is a file name there
    "cat /etc/os-release -n", "grep x /etc/os-release -n",
    // no file: waits on stdin
    "cat", "head -n 5", "grep x",
    "grep -r KEY .", "grep -rn foo .", "grep -R KEY /etc/os-release", "grep --recursive KEY .", "grep KEY .env",
    "grep -f .env /etc/os-release", "grep -d recurse x .", "grep -e x .env",
    // these print a file's lines in their error messages
    "file -f .env", "file -m .env x", "file --files-from .env", "wc --files0-from=.env", "wc --files=.env", "du --files0-from=.env",
    // ps can show environments and arguments, and passwords are passed in both
    "ps", "ps aux", "ps auxe", "ps eww", "ps -ef", "ps -E", "ps -o args", "ps -o pid,command", "ps -A",
])
func readingContentsNeedsApproval(command: String) {
    #expect(ShellPolicy.classify(command) == .needsApproval)
}

// MARK: Mode gate

@Test(arguments: [
    (AIMode.ask, CommandVerdict.readOnly, Gate.ask), (.ask, .needsApproval, .ask), (.ask, .rejected("x"), .ask),
    (.safe, .readOnly, .run), (.safe, .needsApproval, .ask), (.safe, .rejected("x"), .ask),
    (.full, .readOnly, .run), (.full, .needsApproval, .run), (.full, .rejected("x"), .ask),
])
func modeGate(mode: AIMode, verdict: CommandVerdict, expected: Gate) {
    #expect(mode.gate(for: verdict) == expected)
}
