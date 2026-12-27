#pragma once

#ifdef CHARM_CONNECTED_SLEEP
#include <esp_pm.h>
#include <esp_private/pm_impl.h>
#include <driver/gpio.h>
#include <freertos/semphr.h>

#if !CONFIG_PM_ENABLE || !CONFIG_FREERTOS_USE_TICKLESS_IDLE || !CONFIG_BT_CTRL_MAIN_XTAL_PU_DURING_LIGHT_SLEEP
#error Connected sleep requires tickless power management and the BLE crystal clock
#endif

namespace connectedSleep {
constexpr gpio_num_t buttons[] = {GPIO_NUM_11, GPIO_NUM_12};
static SemaphoreHandle_t pressed;
static esp_pm_lock_handle_t active;
static bool ready;
static uint32_t waits;
static uint32_t testStart;
static void report() {
    Serial.printf("CHARM POWER ready=%u waits=%u\n",
                  unsigned(ready), unsigned(waits));
    char *data = nullptr;
    size_t size = 0;
    if (FILE *stream = open_memstream(&data, &size)) {
        esp_pm_impl_dump_stats(stream);
        fclose(stream);
        if (data) Serial.write(reinterpret_cast<const uint8_t *>(data), size);
        free(data);
    }
}

// A held button must not repeatedly interrupt the CPU. Rearm only on the
// next idle wait, after the main loop has handled the press and release.
static void IRAM_ATTR wake(void *arg) {
    gpio_intr_disable(static_cast<gpio_num_t>(reinterpret_cast<uintptr_t>(arg)));
    BaseType_t resume = pdFALSE;
    xSemaphoreGiveFromISR(pressed, &resume);
    if (resume) portYIELD_FROM_ISR();
}

static void begin() {
    pressed = xSemaphoreCreateBinary();
    if (!pressed) return;
    auto result = gpio_install_isr_service(0);
    if (result != ESP_OK && result != ESP_ERR_INVALID_STATE) return;
    for (auto pin : buttons) {
        if (gpio_isr_handler_add(pin, wake, reinterpret_cast<void *>(uintptr_t(pin))) != ESP_OK ||
            gpio_intr_disable(pin) != ESP_OK ||
            gpio_set_intr_type(pin, GPIO_INTR_LOW_LEVEL) != ESP_OK) return;
    }
    if (esp_pm_lock_create(ESP_PM_CPU_FREQ_MAX, 0, "charm", &active) != ESP_OK ||
        esp_pm_lock_acquire(active) != ESP_OK) return;
    const esp_pm_config_esp32s3_t config{160, 40, true};
    ready = esp_pm_configure(&config) == ESP_OK;
}

static bool wait() {
    if (!ready) return false;
    bool armed = esp_sleep_enable_gpio_wakeup() == ESP_OK;
    for (auto pin : buttons) {
        armed = armed && gpio_wakeup_enable(pin, GPIO_INTR_LOW_LEVEL) == ESP_OK &&
                gpio_intr_enable(pin) == ESP_OK;
    }
    if (armed) {
        // Release only during this wait. Drivers and BLE can still veto sleep.
        ++waits;
        esp_pm_lock_release(active);
        xSemaphoreTake(pressed, pdMS_TO_TICKS(150));
        esp_pm_lock_acquire(active);
    }
    for (auto pin : buttons) {
        gpio_intr_disable(pin);
        gpio_wakeup_disable(pin);
    }
    esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_GPIO);
    return armed;
}
}
#endif
