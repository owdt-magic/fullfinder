#pragma once

#include <atomic>
#include <functional>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <sys/types.h>

namespace ff {

// Owns a pseudo-terminal running the user's shell. Pure POSIX/C++ —
// no UI dependencies. Output is delivered on a background reader
// thread; callers are responsible for marshalling to their UI thread.
class TerminalSession {
public:
    using OutputHandler = std::function<void(const char* data, size_t len)>;
    using ExitHandler = std::function<void()>;
    using EnvVar = std::pair<std::string, std::string>;

    TerminalSession() = default;
    ~TerminalSession();

    TerminalSession(const TerminalSession&) = delete;
    TerminalSession& operator=(const TerminalSession&) = delete;

    bool start(const std::string& shellPath,
               const std::string& workingDirectory,
               OutputHandler onOutput,
               const std::vector<EnvVar>& extraEnv = {});

    // Run an arbitrary program on the pty (e.g. `emacs -nw file`)
    // instead of an interactive shell.
    bool startProgram(const std::string& program,
                      const std::vector<std::string>& args,
                      const std::string& workingDirectory,
                      OutputHandler onOutput,
                      const std::vector<EnvVar>& extraEnv = {});

    // Fires once on the reader thread when the child's pty closes
    // (process exited). Set before start.
    void setExitHandler(ExitHandler h) { onExit_ = std::move(h); }

    void stop();

    void write(const char* data, size_t len);
    void writeString(const std::string& s) { write(s.data(), s.size()); }

    // Silent cwd sync: the shell was started with a trap (see the zsh
    // shim in the UI layer) that reads this control file and cd's on
    // SIGUSR1 — nothing is typed into the shell, nothing hits history.
    void enableCwdSync(const std::string& controlFilePath) { cwdFile_ = controlFilePath; }
    bool supportsSilentCwdSync() const { return !cwdFile_.empty(); }

    // Follow the file panes: silently when the shim is active,
    // otherwise by typing a `cd` line (fallback for non-zsh shells).
    void syncDirectory(const std::string& path);

    void setWindowSize(int cols, int rows);

    bool running() const { return running_.load(); }
    pid_t shellPid() const { return pid_; }

private:
    int fd_ = -1;
    pid_t pid_ = -1;
    std::thread reader_;
    std::atomic<bool> running_{false};
    OutputHandler onOutput_;
    ExitHandler onExit_;
    std::string cwdFile_;

    bool launch(const std::string& program,
                const std::vector<std::string>& args,
                const std::string& workingDirectory,
                OutputHandler onOutput,
                const std::vector<EnvVar>& extraEnv);
};

}  // namespace ff
