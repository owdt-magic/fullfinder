#include "core/TerminalSession.h"
#include "core/PathUtils.h"

#include <cstdio>
#include <csignal>
#include <cstdlib>

#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

namespace ff {

TerminalSession::~TerminalSession() {
    stop();
}

bool TerminalSession::start(const std::string& shellPath,
                            const std::string& workingDirectory,
                            OutputHandler onOutput,
                            const std::vector<EnvVar>& extraEnv) {
    return launch(shellPath, {"-i", "-l"}, workingDirectory, std::move(onOutput), extraEnv);
}

bool TerminalSession::startProgram(const std::string& program,
                                   const std::vector<std::string>& args,
                                   const std::string& workingDirectory,
                                   OutputHandler onOutput,
                                   const std::vector<EnvVar>& extraEnv) {
    return launch(program, args, workingDirectory, std::move(onOutput), extraEnv);
}

bool TerminalSession::launch(const std::string& program,
                             const std::vector<std::string>& args,
                             const std::string& workingDirectory,
                             OutputHandler onOutput,
                             const std::vector<EnvVar>& extraEnv) {
    if (running_.load()) return false;
    onOutput_ = std::move(onOutput);

    struct winsize ws = {};
    ws.ws_row = 24;
    ws.ws_col = 80;

    pid_t pid = forkpty(&fd_, nullptr, nullptr, &ws);
    if (pid < 0) return false;

    if (pid == 0) {
        // Child: become the program.
        if (!workingDirectory.empty()) {
            (void)chdir(workingDirectory.c_str());
        }
        // SIGUSR1's default action is terminate: if the cwd-sync signal
        // arrives before the shell installs its trap (slow .zshrc), it
        // must be ignored, not fatal. SIG_IGN survives exec; zsh's
        // interactive TRAPUSR1 overrides it once startup finishes.
        signal(SIGUSR1, SIG_IGN);
        setenv("TERM", "xterm-256color", 1);
        for (const EnvVar& kv : extraEnv) {
            setenv(kv.first.c_str(), kv.second.c_str(), 1);
        }
        std::vector<char*> argv;
        argv.push_back(const_cast<char*>(program.c_str()));
        for (const std::string& a : args) {
            argv.push_back(const_cast<char*>(a.c_str()));
        }
        argv.push_back(nullptr);
        execvp(program.c_str(), argv.data());
        _exit(127);
    }

    pid_ = pid;
    running_.store(true);

    reader_ = std::thread([this] {
        char buf[8192];
        for (;;) {
            ssize_t n = ::read(fd_, buf, sizeof buf);
            if (n <= 0) break;
            if (onOutput_) onOutput_(buf, static_cast<size_t>(n));
        }
        running_.store(false);
        if (onExit_) onExit_();
    });
    return true;
}

void TerminalSession::stop() {
    if (pid_ > 0) {
        kill(pid_, SIGHUP);
    }
    if (fd_ >= 0) {
        close(fd_);
        fd_ = -1;
    }
    if (reader_.joinable()) reader_.join();
    if (pid_ > 0) {
        int status = 0;
        waitpid(pid_, &status, WNOHANG);
        pid_ = -1;
    }
    running_.store(false);
}

void TerminalSession::write(const char* data, size_t len) {
    if (fd_ >= 0 && len > 0) {
        (void)::write(fd_, data, len);
    }
}

void TerminalSession::syncDirectory(const std::string& path) {
    if (!running_.load()) return;
    if (cwdFile_.empty()) {
        // Fallback for non-zsh shells: a visible cd line.
        writeString("cd " + shellQuote(path) + "\n");
        return;
    }
    // Atomic-enough write: tmp file + rename, then poke the shell trap.
    std::string tmp = cwdFile_ + ".tmp";
    if (FILE* f = fopen(tmp.c_str(), "w")) {
        fwrite(path.data(), 1, path.size(), f);
        fputc('\n', f);
        fclose(f);
        rename(tmp.c_str(), cwdFile_.c_str());
    }
    if (pid_ > 0) kill(pid_, SIGUSR1);
}

void TerminalSession::setWindowSize(int cols, int rows) {
    if (fd_ < 0) return;
    struct winsize ws = {};
    ws.ws_col = static_cast<unsigned short>(cols);
    ws.ws_row = static_cast<unsigned short>(rows);
    ioctl(fd_, TIOCSWINSZ, &ws);
}

}  // namespace ff
