// libfreenect из Homebrew. Путь заголовка берётся из pkg-config (libfreenect.pc);
// если Xcode не нашёл pkg-config, используем стандартный путь Homebrew на Apple Silicon.
#if __has_include(<libfreenect.h>)
#include <libfreenect.h>
#include <libfreenect_audio.h>
#else
#include "/opt/homebrew/include/libfreenect/libfreenect.h"
#include "/opt/homebrew/include/libfreenect/libfreenect_audio.h"
#endif
