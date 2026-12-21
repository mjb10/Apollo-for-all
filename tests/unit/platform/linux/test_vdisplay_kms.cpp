/**
 * @file tests/unit/platform/linux/test_vdisplay_kms.cpp
 * @brief Test src/platform/linux/virtual_display/kms_connector.*.
 */
#ifdef __linux__
  #include "../../../tests_common.h"

  #include <src/platform/child_wait.h>
  #include <src/platform/linux/virtual_display/kms_connector.h>

  #include <atomic>
  #include <chrono>
  #include <cstdlib>
  #include <filesystem>
  #include <fstream>
  #include <mutex>
  #include <shared_mutex>
  #include <string>
  #include <sys/wait.h>
  #include <thread>
  #include <unistd.h>

  namespace fs = std::filesystem;
  using namespace platf::vdisplay::kms;
  using namespace std::chrono_literals;

  namespace {

    /**
     * @brief Fake /sys/class/drm tree in a unique temporary directory, removed on destruction.
     */
    class fake_drm_t {
    public:
      fake_drm_t() {
        static int counter = 0;
        root_ = fs::temp_directory_path() / ("apollo-vdisplay-test-" + std::to_string(::getpid()) + "-" + std::to_string(counter++));
        fs::create_directories(root_ / "cls");
        fs::create_directories(root_ / "pci");
        fs::create_directories(root_ / "drivers");
      }

      ~fake_drm_t() {
        std::error_code ec;
        fs::remove_all(root_, ec);
      }

      std::string sysfs() const {
        return (root_ / "cls").string();
      }

      /**
       * @brief Creates <sysfs>/<card> whose "device" points at a PCI slot dir bound to <driver>.
       */
      void add_card(const std::string &card, const std::string &slot, const std::string &driver) {
        fs::create_directories(root_ / "drivers" / driver);
        const fs::path dev = root_ / "pci" / slot;
        fs::create_directories(dev);
        fs::create_symlink(root_ / "drivers" / driver, dev / "driver");
        fs::create_directories(root_ / "cls" / card);
        fs::create_symlink(dev, root_ / "cls" / card / "device");
      }

      /**
       * @brief Creates <sysfs>/<name>/status with the given content (a connector entry).
       */
      void add_connector(const std::string &name, const std::string &status) {
        const fs::path dir = root_ / "cls" / name;
        fs::create_directories(dir);
        std::ofstream(dir / "status") << status << "\n";
      }

      void set_status(const std::string &name, const std::string &status) {
        std::ofstream(root_ / "cls" / name / "status") << status << "\n";
      }

    private:
      fs::path root_;
    };

    connector_t make_connector(const std::string &card, const std::string &name, const std::string &driver, bool connected) {
      connector_t c;
      c.card = card;
      c.name = name;
      c.driver = driver;
      c.pci_slot = "";
      c.sysfs_path = "/unused/" + card + "-" + name;
      c.connected = connected;
      return c;
    }

    connector_t find_connector(const std::vector<connector_t> &list, const std::string &card, const std::string &name) {
      for (const auto &c : list) {
        if (c.card == card && c.name == name) {
          return c;
        }
      }
      ADD_FAILURE() << "connector " << card << "-" << name << " not found";
      return {};
    }
  }  // namespace

  TEST(VdisplayKms, ListConnectorsReadsFakeTree) {
    fake_drm_t drm;
    drm.add_card("card0", "0000:00:02.0", "i915");
    drm.add_connector("card0-eDP-1", "connected");
    drm.add_connector("card0-HDMI-A-1", "disconnected");

    const auto list = list_connectors(drm.sysfs());
    ASSERT_EQ(list.size(), 2u);

    const auto hdmi = find_connector(list, "card0", "HDMI-A-1");
    EXPECT_EQ(hdmi.driver, "i915");
    EXPECT_EQ(hdmi.pci_slot, "0000:00:02.0");
    EXPECT_FALSE(hdmi.connected);
    EXPECT_EQ(hdmi.sysfs_path, (fs::path(drm.sysfs()) / "card0-HDMI-A-1").string());

    const auto edp = find_connector(list, "card0", "eDP-1");
    EXPECT_TRUE(edp.connected);
  }

  TEST(VdisplayKms, ListConnectorsSortsByCardNumberThenName) {
    fake_drm_t drm;
    // "card10" must come after "card2" (numeric order, not string order).
    drm.add_connector("card10-DP-1", "disconnected");
    drm.add_connector("card2-HDMI-A-1", "disconnected");
    drm.add_connector("card2-DP-2", "disconnected");
    drm.add_connector("card2-DP-1", "disconnected");

    const auto list = list_connectors(drm.sysfs());
    ASSERT_EQ(list.size(), 4u);
    EXPECT_EQ(list[0].card + "-" + list[0].name, "card2-DP-1");
    EXPECT_EQ(list[1].card + "-" + list[1].name, "card2-DP-2");
    EXPECT_EQ(list[2].card + "-" + list[2].name, "card2-HDMI-A-1");
    EXPECT_EQ(list[3].card + "-" + list[3].name, "card10-DP-1");
  }

  TEST(VdisplayKms, ListConnectorsSkipsOtherEntries) {
    fake_drm_t drm;
    drm.add_connector("card0-DP-1", "disconnected");
    fs::create_directories(fs::path(drm.sysfs()) / "card0");
    fs::create_directories(fs::path(drm.sysfs()) / "renderD128");
    std::ofstream(fs::path(drm.sysfs()) / "version") << "1\n";

    const auto list = list_connectors(drm.sysfs());
    ASSERT_EQ(list.size(), 1u);
    EXPECT_EQ(list[0].name, "DP-1");
    EXPECT_EQ(list[0].driver, "");  // no device/driver link
  }

  TEST(VdisplayKms, ListConnectorsMissingRootIsEmpty) {
    fake_drm_t drm;
    EXPECT_TRUE(list_connectors((fs::path(drm.sysfs()) / "does-not-exist").string()).empty());
  }

  TEST(VdisplayKms, PickPrefersHdmiOverDp) {
    const std::vector<connector_t> list = {
      make_connector("card0", "DP-1", "i915", false),
      make_connector("card0", "HDMI-A-1", "i915", false),
    };
    const auto picked = pick_free_connector(list);
    ASSERT_TRUE(picked.has_value());
    EXPECT_EQ(picked->name, "HDMI-A-1");
  }

  TEST(VdisplayKms, PickPrefersLowerCardThenConnectorNumber) {
    const std::vector<connector_t> list = {
      make_connector("card1", "HDMI-A-1", "amdgpu", false),
      make_connector("card0", "HDMI-A-2", "i915", false),
      make_connector("card0", "HDMI-A-1", "i915", false),
    };
    const auto picked = pick_free_connector(list);
    ASSERT_TRUE(picked.has_value());
    EXPECT_EQ(picked->card, "card0");
    EXPECT_EQ(picked->name, "HDMI-A-1");
  }

  TEST(VdisplayKms, PickSkipsEdpAndLvds) {
    const std::vector<connector_t> list = {
      make_connector("card0", "eDP-1", "i915", false),
      make_connector("card0", "LVDS-1", "i915", false),
    };
    EXPECT_FALSE(pick_free_connector(list).has_value());
  }

  TEST(VdisplayKms, PickSkipsNvidiaDriver) {
    const std::vector<connector_t> list = {
      make_connector("card0", "HDMI-A-1", "nvidia", false),
      make_connector("card1", "DP-1", "amdgpu", false),
    };
    const auto picked = pick_free_connector(list);
    ASSERT_TRUE(picked.has_value());
    EXPECT_EQ(picked->card, "card1");
    EXPECT_EQ(picked->name, "DP-1");
  }

  TEST(VdisplayKms, PickSkipsConnectedConnectors) {
    const std::vector<connector_t> list = {
      make_connector("card0", "HDMI-A-1", "i915", true),
      make_connector("card0", "DP-1", "i915", false),
    };
    const auto picked = pick_free_connector(list);
    ASSERT_TRUE(picked.has_value());
    EXPECT_EQ(picked->name, "DP-1");
  }

  TEST(VdisplayKms, PickPreferredCardWins) {
    const std::vector<connector_t> list = {
      make_connector("card0", "HDMI-A-1", "i915", false),
      make_connector("card1", "DP-1", "amdgpu", false),
    };
    const auto preferred = pick_free_connector(list, "card1");
    ASSERT_TRUE(preferred.has_value());
    EXPECT_EQ(preferred->card, "card1");

    const auto unpreferred = pick_free_connector(list);
    ASSERT_TRUE(unpreferred.has_value());
    EXPECT_EQ(unpreferred->card, "card0");
  }

  TEST(VdisplayKms, PickEmptyListIsNullopt) {
    EXPECT_FALSE(pick_free_connector({}).has_value());
  }

  TEST(VdisplayKms, DriverSupportsEdidOverride) {
    EXPECT_TRUE(driver_supports_edid_override("i915"));
    EXPECT_TRUE(driver_supports_edid_override("xe"));
    EXPECT_TRUE(driver_supports_edid_override("amdgpu"));
    EXPECT_TRUE(driver_supports_edid_override("radeon"));
    EXPECT_TRUE(driver_supports_edid_override("nouveau"));
    EXPECT_FALSE(driver_supports_edid_override("nvidia"));
  }

  TEST(VdisplayKms, WaitForStatusTimesOut) {
    fake_drm_t drm;
    drm.add_connector("card0-HDMI-A-1", "disconnected");
    const auto c = find_connector(list_connectors(drm.sysfs()), "card0", "HDMI-A-1");

    const auto start = std::chrono::steady_clock::now();
    EXPECT_FALSE(wait_for_status(c, true, 300ms));
    EXPECT_GE(std::chrono::steady_clock::now() - start, 250ms);
  }

  TEST(VdisplayKms, WaitForStatusSeesChange) {
    fake_drm_t drm;
    drm.add_connector("card0-HDMI-A-1", "disconnected");
    const auto c = find_connector(list_connectors(drm.sysfs()), "card0", "HDMI-A-1");
    EXPECT_TRUE(wait_for_status(c, false, 0ms));

    std::thread writer([&drm] {
      std::this_thread::sleep_for(200ms);
      drm.set_status("card0-HDMI-A-1", "connected");
    });
    EXPECT_TRUE(wait_for_status(c, true, 3s));
    writer.join();
  }

  TEST(VdisplayKms, RunHelperKeepsItsChildFromTheReaper) {
    if (::geteuid() != 0) {
      GTEST_SKIP() << "run_helper uses sudo when not root";
    }

    // A fake helper that takes a moment and exits with a known code
    const fs::path dir = fs::temp_directory_path() / ("apollo-vdisplay-reaper-test-" + std::to_string(::getpid()));
    fs::create_directories(dir);
    const fs::path helper = dir / "helper";
    {
      std::ofstream out(helper);
      out << "#!/bin/sh\nsleep 0.05\nexit 3\n";
    }
    fs::permissions(helper, fs::perms::owner_all);
    const char *previous = std::getenv("APOLLO_VDISPLAY_HELPER");
    const bool had_previous = previous != nullptr;
    const std::string saved = had_previous ? previous : "";
    ::setenv("APOLLO_VDISPLAY_HELPER", helper.c_str(), 1);

    // The same loop as the reaper in proc::proc_t::running()
    std::atomic<bool> stop {false};
    std::thread reaper([&stop]() {
      while (!stop) {
        {
          std::unique_lock<std::shared_mutex> lock(platf::child_wait_mutex(), std::try_to_lock);
          if (lock.owns_lock()) {
            while (waitpid(-1, nullptr, WNOHANG) > 0);
          }
        }
        std::this_thread::sleep_for(1ms);
      }
    });

    for (int i = 0; i < 20; ++i) {
      EXPECT_EQ(run_helper({"check"}).exit_code, 3) << "attempt " << i;
    }

    stop = true;
    reaper.join();
    if (had_previous) {
      ::setenv("APOLLO_VDISPLAY_HELPER", saved.c_str(), 1);
    } else {
      ::unsetenv("APOLLO_VDISPLAY_HELPER");
    }
    std::error_code ec;
    fs::remove_all(dir, ec);
  }
#endif
