#ifndef DICTATE_CWHISPER_SHIM_H
#define DICTATE_CWHISPER_SHIM_H

#include "../../third_party/whisper.cpp/ggml/include/ggml.h"
#include "../../third_party/whisper.cpp/ggml/include/ggml-cpu.h"
#include "../../third_party/whisper.cpp/include/whisper.h"

// 말글 패치(patches/whisper-mmap.patch)가 whisper.cpp 에 더한 것. 패치는 빌드 때 적용된 사본에만 있어서
// 위의 원본 헤더에는 없다. 그래서 여기서 선언하며, 패치 안의 whisper.h 부분과 모양이 같아야 한다.
struct whisper_mmap_info {
    bool   used;      // 가중치가 복사본 매핑으로 올라갔는가
    bool   built;     // 이번 올림에서 복사본을 만들었는가
    double build_ms;  // 복사본을 만드는 데 걸린 시간
    size_t bytes;     // 복사본 크기(바이트)
};

struct whisper_context * whisper_init_from_file_with_params_mmap(const char * path_model, const char * path_mmap, struct whisper_context_params params);
struct whisper_mmap_info whisper_get_mmap_info(const struct whisper_context * ctx);

#endif
