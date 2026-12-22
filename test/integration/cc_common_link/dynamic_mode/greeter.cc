#include <sstream>
#include <string>

extern "C" int greeting_length(int repeat) {
    std::ostringstream greeting;
    for (int i = 0; i < repeat; ++i) {
        greeting << "hello";
    }
    return static_cast<int>(greeting.str().size());
}
