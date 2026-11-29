// CTRE benchmark binary.
//
// Mirrors `bench/bench.zig` workload-for-workload (corpus layout, pattern,
// rounds, scenario names) so both engines produce directly comparable lines.
//
// Usage: ctre-bench [rounds] [scenario]
//   rounds   default 5; each round scans the whole corpus
//   scenario bool-dense | captures-dense | bool-sparse | captures-sparse |
//            all (default). Running a single scenario per process keeps
//            measurements independent of scenario order.

#include <ctre.hpp>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>

namespace {

constexpr std::size_t kLineCount = 300000;

std::string build_corpus(bool dense) {
    std::string corpus;
    corpus.reserve(kLineCount * 32);
    for (std::size_t i = 0; i < kLineCount; ++i) {
        corpus += (dense || i % 8 == 0)
            ? "prefix alpha 01234567A suffix\n"
            : "prefix alpha 01234567Z suffix\n";
    }
    return corpus;
}

template <bool Capture>
void scenario(const char* name, const std::string& corpus, int rounds) {
    std::uint64_t matches = 0;
    std::uint64_t checksum = 0;
    const auto started = std::chrono::steady_clock::now();
    for (int round = 0; round < rounds; ++round) {
        std::size_t line_start = 0;
        for (std::size_t i = 0; i < corpus.size(); ++i) {
            if (corpus[i] != '\n') continue;
            const std::string_view line(corpus.data() + line_start, i - line_start);
            if constexpr (Capture) {
                if (auto m = ctre::search<"([0-9]{4,16})?A">(line)) {
                    ++matches;
                    checksum += m.get<1>().size();
                }
            } else {
                if (ctre::search<"([0-9]{4,16})?A">(line)) {
                    ++matches;
                    checksum += line.size();
                }
            }
            line_start = i + 1;
        }
    }
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - started).count();
    std::printf("%s matches=%llu checksum=%llu elapsed_ms=%lld\n", name,
        static_cast<unsigned long long>(matches),
        static_cast<unsigned long long>(checksum),
        static_cast<long long>(elapsed));
}

} // namespace

int main(int argc, char** argv) {
    const int rounds = (argc > 1) ? std::atoi(argv[1]) : 5;
    const char* only = (argc > 2) ? argv[2] : "all";
    const auto wanted = [only](const char* name) {
        return std::strcmp(only, "all") == 0 || std::strcmp(only, name) == 0;
    };

    if (wanted("bool-dense")) {
        const auto dense = build_corpus(true);
        scenario<false>("ctre-bool-dense", dense, rounds);
    }
    if (wanted("captures-dense")) {
        const auto dense = build_corpus(true);
        scenario<true>("ctre-captures-dense", dense, rounds);
    }
    if (wanted("bool-sparse")) {
        const auto sparse = build_corpus(false);
        scenario<false>("ctre-bool-sparse", sparse, rounds);
    }
    if (wanted("captures-sparse")) {
        const auto sparse = build_corpus(false);
        scenario<true>("ctre-captures-sparse", sparse, rounds);
    }
    return 0;
}
