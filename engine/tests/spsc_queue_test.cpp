#include <gtest/gtest.h>

#include <cstddef>
#include <thread>

#include "core/spsc_queue.h"

using musian::SpscQueue;

TEST(SpscQueue, PushPopOrder) {
  SpscQueue<int, 8> q;
  EXPECT_TRUE(q.push(1));
  EXPECT_TRUE(q.push(2));
  EXPECT_TRUE(q.push(3));
  int v = 0;
  EXPECT_TRUE(q.pop(v));
  EXPECT_EQ(v, 1);
  EXPECT_TRUE(q.pop(v));
  EXPECT_EQ(v, 2);
  EXPECT_TRUE(q.pop(v));
  EXPECT_EQ(v, 3);
}

TEST(SpscQueue, FullReturnsFalse) {
  SpscQueue<int, 4> q;
  EXPECT_TRUE(q.push(1));
  EXPECT_TRUE(q.push(2));
  EXPECT_TRUE(q.push(3));
  EXPECT_FALSE(q.push(4));
}

TEST(SpscQueue, EmptyPopFalse) {
  SpscQueue<int, 4> q;
  int v = 0;
  EXPECT_FALSE(q.pop(v));
}

TEST(SpscQueue, ThreadedTransfer) {
  constexpr int kCount = 1'000'000;
  SpscQueue<int, 1024> q;
  std::thread producer([&q] {
    for (int i = 0; i < kCount; ++i) {
      while (!q.push(i)) std::this_thread::yield();
    }
  });
  bool ordered = true;
  for (int expected = 0; expected < kCount; ++expected) {
    int v = -1;
    while (!q.pop(v)) std::this_thread::yield();
    if (v != expected) { ordered = false; break; }
  }
  if (!ordered) {
    // Drain so the producer can finish.
    int v;
    while (!q.pop(v)) std::this_thread::yield();
  }
  producer.join();
  EXPECT_TRUE(ordered);
}
