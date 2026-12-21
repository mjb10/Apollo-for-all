/**
 * @file src/platform/child_wait.h
 * @brief Keeps the process reaper from collecting a child that other code waits for.
 */
#pragma once

#include <mutex>
#include <shared_mutex>

namespace platf {
  /**
   * @brief Lock between the process reaper and code that waits for a child of its own.
   *
   * proc::proc_t::running() collects every finished child with waitpid(-1). Code that starts a command and then
   * waits for it with waitpid(pid) holds a shared lock from before the start until the child is collected. The
   * reaper only runs when it gets the lock alone, so it never takes that child and its exit status.
   * @return The process-wide lock.
   */
  inline std::shared_mutex &child_wait_mutex() {
    static std::shared_mutex mutex;
    return mutex;
  }
}  // namespace platf
