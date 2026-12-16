#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <climits>
#include <cmath>
#include <cstddef>
#include <thread>
#include <vector>

#include "filter2.h"
#include "module2.h"

namespace {

using Pixel = PIXEL_RGBA;

constexpr int kMaxSide = 32768;
constexpr long long kMaxPixels = 1LL << 28;
constexpr long long kParallelMinPixels = 1LL << 20;
constexpr int kColumnTile = 128;

struct LineState {
    double luminance_sum = 0.0;
    int draw_pixels = 0;
    int remaining_drawing = 0;
    int remaining_interval = 0;
};

struct Params {
    double omega;
    double phase;
    int drawing_count;
    int interval_count;
    int line_width;
    bool invert;
    Pixel white_pixel;
    Pixel black_pixel;
};

inline void process_pixel(Pixel& pixel, LineState& state, const Params& params) {
    const int luminance = (pixel.r + pixel.g + pixel.b) / 3;
    // Division (not reciprocal multiplication) keeps results identical to the
    // original implementation in floating-point boundary cases.
    state.luminance_sum += params.invert
        ? luminance / params.omega
        : (256 - luminance) / params.omega;

    if (state.luminance_sum >= params.phase) {
        state.luminance_sum = 0.0;
        if (state.remaining_interval == 0 && state.remaining_drawing == 0) {
            state.remaining_drawing = params.drawing_count;
            state.remaining_interval = params.interval_count;
        } else if (state.remaining_interval == 0 && state.remaining_drawing > 0) {
            state.draw_pixels = params.line_width;
            --state.remaining_drawing;
        } else {
            --state.remaining_interval;
        }
    }

    if (state.draw_pixels > 0) {
        pixel = params.white_pixel;
        --state.draw_pixels;
    } else {
        pixel = params.black_pixel;
    }
}

void process_line(
    Pixel* start_pixel,
    int length,
    std::ptrdiff_t step,
    const Params& params
) {
    LineState state;
    state.remaining_drawing = params.drawing_count;
    Pixel* current = start_pixel;
    for (int i = 0; i < length; ++i, current += step) {
        process_pixel(*current, state, params);
    }
}

// Vertical scan in column tiles: per-column state is kept in arrays so that
// memory access stays row-sequential inside each tile. The per-column pixel
// sequence is unchanged, so results match the column-by-column scan exactly.
void process_columns_tiled(
    Pixel* pixels,
    int width,
    int height,
    int x_begin,
    int x_end,
    bool reverse,
    const Params& params
) {
    const int tile_width = x_end - x_begin;
    std::vector<LineState> states(static_cast<size_t>(tile_width));
    for (auto& state : states) {
        state.remaining_drawing = params.drawing_count;
    }
    for (int yi = 0; yi < height; ++yi) {
        const int y = reverse ? (height - 1 - yi) : yi;
        Pixel* row = pixels + static_cast<std::ptrdiff_t>(y) * width;
        for (int x = x_begin; x < x_end; ++x) {
            process_pixel(row[x], states[static_cast<size_t>(x - x_begin)], params);
        }
    }
}

// Runs fn(begin, end) over [0, count) split into contiguous blocks.
// Falls back to a single call for small images.
template <typename Fn>
void run_parallel(int count, long long total_pixels, Fn&& fn) {
    unsigned int threads = std::thread::hardware_concurrency();
    if (threads == 0) {
        threads = 1;
    }
    if (total_pixels < kParallelMinPixels || count <= 1) {
        threads = 1;
    }
    threads = std::min<unsigned int>(threads, static_cast<unsigned int>(count));
    if (threads <= 1) {
        fn(0, count);
        return;
    }
    std::vector<std::thread> workers;
    workers.reserve(threads - 1);
    const int base = count / static_cast<int>(threads);
    const int extra = count % static_cast<int>(threads);
    int begin = 0;
    for (unsigned int t = 0; t < threads; ++t) {
        const int block = base + (static_cast<int>(t) < extra ? 1 : 0);
        const int end = begin + block;
        if (t + 1 == threads) {
            fn(begin, end);
        } else {
            workers.emplace_back([&fn, begin, end] { fn(begin, end); });
        }
        begin = end;
    }
    for (auto& worker : workers) {
        worker.join();
    }
}

int get_rounded_int(SCRIPT_MODULE_PARAM* param, int index, int min_value, int max_value) {
    const double value = param->get_param_double(index);
    if (!std::isfinite(value)) {
        return min_value;
    }
    const long long rounded = std::llround(value);
    if (rounded < min_value) {
        return min_value;
    }
    if (rounded > max_value) {
        return max_value;
    }
    return static_cast<int>(rounded);
}

void main(SCRIPT_MODULE_PARAM* param) {
    if (!param || !param->get_param_num || !param->set_error) {
        return;
    }
    if (param->get_param_num() != 12) {
        param->set_error("main expects 12 arguments");
        return;
    }

    auto* pixels = static_cast<Pixel*>(param->get_param_data(0));
    const int width = param->get_param_int(1);
    const int height = param->get_param_int(2);
    double omega = param->get_param_double(3);
    if (!std::isfinite(omega) || omega < 0.25) {
        omega = 0.25;
    }
    double phase = param->get_param_double(4);
    if (!std::isfinite(phase)) {
        phase = 255.0;
    }
    phase = std::clamp(phase, 0.0, 256.0);
    const int drawing_count = get_rounded_int(param, 5, 0, INT_MAX);
    const int interval_count = get_rounded_int(param, 6, 0, INT_MAX);
    const int direction = get_rounded_int(param, 8, INT_MIN, INT_MAX);
    const bool invert = param->get_param_boolean(9);
    const int opacity_max = get_rounded_int(param, 10, 0, 255);
    const int opacity_min = get_rounded_int(param, 11, 0, 255);

    if (!pixels || width <= 0 || height <= 0 ||
        width > kMaxSide || height > kMaxSide ||
        static_cast<long long>(width) * height > kMaxPixels) {
        param->set_error("invalid image data or image size");
        return;
    }

    const int line_width = get_rounded_int(param, 7, 0, std::max(width, height));

    Params params;
    params.omega = omega;
    params.phase = phase;
    params.drawing_count = drawing_count;
    params.interval_count = interval_count;
    params.line_width = line_width;
    params.invert = invert;
    params.white_pixel = Pixel{255, 255, 255, static_cast<unsigned char>(opacity_max)};
    params.black_pixel = Pixel{0, 0, 0, static_cast<unsigned char>(opacity_min)};

    const long long total_pixels = static_cast<long long>(width) * height;

    const auto process_horizontal = [&](bool reverse) {
        run_parallel(height, total_pixels, [&](int y_begin, int y_end) {
            for (int y = y_begin; y < y_end; ++y) {
                Pixel* line_start = pixels + static_cast<std::ptrdiff_t>(y) * width;
                process_line(
                    reverse ? (line_start + width - 1) : line_start,
                    width,
                    reverse ? -1 : 1,
                    params
                );
            }
        });
    };

    const auto process_vertical = [&](bool reverse) {
        const int tile_count = (width + kColumnTile - 1) / kColumnTile;
        run_parallel(tile_count, total_pixels, [&](int tile_begin, int tile_end) {
            for (int tile = tile_begin; tile < tile_end; ++tile) {
                const int x_begin = tile * kColumnTile;
                const int x_end = std::min(width, x_begin + kColumnTile);
                process_columns_tiled(pixels, width, height, x_begin, x_end, reverse, params);
            }
        });
    };

    switch (direction) {
    case 1:
        process_horizontal(true);
        break;
    case 2:
        process_vertical(false);
        break;
    case 3:
        process_vertical(true);
        break;
    default:
        process_horizontal(false);
        break;
    }
}

SCRIPT_MODULE_FUNCTION functions[] = {
    {L"main", main},
    {nullptr, nullptr},
};

SCRIPT_MODULE_TABLE module = {
    L"Modulator version 1.2 By 🈂️行",
    functions,
};

} // namespace

extern "C" __declspec(dllexport) bool InitializePlugin(DWORD) {
    return true;
}

extern "C" __declspec(dllexport) void UninitializePlugin() {
}

extern "C" __declspec(dllexport) SCRIPT_MODULE_TABLE* GetScriptModuleTable() {
    return &module;
}
