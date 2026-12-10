#pragma once

namespace charm {
class BatteryEstimate {
public:
    int update(int sample, bool batteryOnly) {
        if (sample < 0 || sample > 100) return percent_;
        if (percent_ < 0) {
            filtered_ = percent_ = sample;
            return percent_;
        }
        filtered_ += (sample - filtered_) * 0.2f;
        const int estimate = static_cast<int>(filtered_ + 0.5f);
        if (estimate <= percent_ - 2 || (estimate >= percent_ + 2 && !batteryOnly)) {
            percent_ = estimate;
        } else if (sample == 0 && estimate == 0) {
            percent_ = 0;
        } else if (sample == 100 && estimate == 100 && !batteryOnly) {
            percent_ = 100;
        }
        return percent_;
    }

private:
    float filtered_ = 0;
    int percent_ = -1;
};
}
