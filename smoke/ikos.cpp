// What IKOS is in the image for: a reader right for a file of any size and any number of reads. What
// makes it so is `count <= size - at`, between three numbers that nobody knows, so only the polyhedra
// see it; built with -D FAR, the check forgets where the reader is.
extern "C" {
unsigned __ikos_nondet_uint(void);
void __ikos_abstract_mem(void *, unsigned long);
}

int main() {
    unsigned char bytes[4096];
    __ikos_abstract_mem(bytes, sizeof bytes);
    const unsigned long size = __ikos_nondet_uint();
    if (size > sizeof bytes) return 0;
    unsigned long at = 0;
    int sum = 0;
    while (__ikos_nondet_uint() != 0) {
        const unsigned long count = __ikos_nondet_uint();
#ifdef FAR
        if (count < 1 || count > size) continue;
#else
        if (count < 1 || count > size - at) continue;
#endif
        at += count;
        sum = bytes[at - 1];
    }
    return sum;
}
