/**
 * @file src/platform/macos/standby.mm
 * @brief Keeps the Mac awake while it is on the charger. See standby.h.
 */

// standard includes
#include <chrono>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>

// local includes
#include "src/logging.h"
#include "src/platform/macos/standby.h"

namespace platf::standby {
  using namespace std::literals;

  namespace {
    constexpr auto check_interval = 250ms;  ///< macOS clears the lid flag when the charger is plugged in or unplugged, so it is renewed often.

    /**
     * @brief Renews the charger request every check_interval until destroyed.
     */
    class watcher_t : public deinit_t {
    public:
      watcher_t() {
        thread = std::thread([this]() { run(); });
      }

      ~watcher_t() override {
        {
          std::lock_guard lock(mutex);
          running = false;
        }
        wake.notify_all();
        thread.join();
        power::stay_awake_on_charger(false);
      }

    private:
      std::mutex mutex;
      std::condition_variable wake;
      bool running = true;
      std::thread thread;

      void run() {
        bool was_on = false;
        std::unique_lock lock(mutex);
        while (running) {
          lock.unlock();
          const bool on = detail::stay_awake(power::lid(), power::on_charger());
          power::stay_awake_on_charger(on);
          if (on != was_on) {
            if (on) {
              BOOST_LOG(info) << "On the charger: the Mac stays awake, even with the lid closed, so clients can connect"sv;
            } else {
              BOOST_LOG(info) << "On the battery: closing the lid puts the Mac to sleep again"sv;
            }
            was_on = on;
          }

          lock.lock();
          wake.wait_for(lock, check_interval, [this]() { return !running; });
        }
      }
    };
  }  // namespace

  namespace detail {
    bool stay_awake(power::lid_e lid, bool on_charger) {
      return lid != power::lid_e::none && on_charger;
    }
  }  // namespace detail

  std::unique_ptr<deinit_t> start() {
    if (power::lid() == power::lid_e::none) {
      return nullptr;
    }
    return std::make_unique<watcher_t>();
  }
}  // namespace platf::standby
