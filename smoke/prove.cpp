// What ESBMC is in the image for: a function right for EVERY input, or the input it is wrong for. at() reads
// one of a file's bytes and answers 0 past the end; built with -D FAR its check is a step too far.
#include <cstddef>
#include <span>

namespace {

#ifdef FAR
bool inside(std::size_t i, std::size_t size) { return i <= size; }
#else
bool inside(std::size_t i, std::size_t size) { return i < size; }
#endif

int at(std::span<const unsigned char> bytes, std::size_t i) {
    return inside(i, bytes.size()) ? bytes[i] : 0;
}

} // namespace

unsigned nondet_uint();

int main() {
    unsigned char bytes[8] = {};
    const std::size_t size = nondet_uint();
    __ESBMC_assume(size <= 8);
    __ESBMC_assert(at(std::span<const unsigned char>(bytes, size), nondet_uint()) == 0, "a byte of the file, or 0");
    return 0;
}
