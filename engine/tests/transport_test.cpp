#include <gtest/gtest.h>

#include "core/transport.h"

using musian::Transport;

TEST(Transport, StoppedAdvancesNothing) {
  Transport t(48000);
  Transport::Segment seg[2] = {};
  EXPECT_FALSE(t.isPlaying());
  EXPECT_EQ(t.advance(256, seg), 0);
  EXPECT_EQ(t.position(), 0);
}

TEST(Transport, PlayAdvances) {
  Transport t(48000);
  t.play();
  Transport::Segment seg[2] = {};
  ASSERT_EQ(t.advance(256, seg), 1);
  EXPECT_EQ(seg[0].timelineFrame, 0);
  EXPECT_EQ(seg[0].bufferOffset, 0);
  EXPECT_EQ(seg[0].length, 256);
  EXPECT_EQ(t.position(), 256);
}

TEST(Transport, LoopWraps) {
  Transport t(48000);
  ASSERT_TRUE(t.setLoop(0, 1000, true));
  t.setPosition(900);
  t.play();
  Transport::Segment seg[2] = {};
  ASSERT_EQ(t.advance(256, seg), 2);
  EXPECT_EQ(seg[0].timelineFrame, 900);
  EXPECT_EQ(seg[0].bufferOffset, 0);
  EXPECT_EQ(seg[0].length, 100);
  EXPECT_EQ(seg[1].timelineFrame, 0);
  EXPECT_EQ(seg[1].bufferOffset, 100);
  EXPECT_EQ(seg[1].length, 156);
  EXPECT_EQ(t.position(), 156);
}

TEST(Transport, LoopEndExactlyAtBoundary) {
  Transport t(48000);
  ASSERT_TRUE(t.setLoop(0, 1000, true));
  t.setPosition(744);
  t.play();
  Transport::Segment seg[2] = {};
  ASSERT_EQ(t.advance(256, seg), 1);
  EXPECT_EQ(seg[0].length, 256);
  EXPECT_EQ(t.position(), 1000);
  ASSERT_EQ(t.advance(10, seg), 1);  // position == loopEnd wraps first
  EXPECT_EQ(seg[0].timelineFrame, 0);
  EXPECT_EQ(t.position(), 10);
}

TEST(Transport, PositionPastLoopJumpsToStart) {
  Transport t(48000);
  ASSERT_TRUE(t.setLoop(100, 200, true));
  t.setPosition(5000);
  t.play();
  Transport::Segment seg[2] = {};
  ASSERT_EQ(t.advance(50, seg), 1);
  EXPECT_EQ(seg[0].timelineFrame, 100);
  EXPECT_EQ(t.position(), 150);
}

TEST(Transport, NonPositiveAdvanceReturnsZero) {
  Transport t(48000);
  t.play();
  Transport::Segment seg[2] = {};
  EXPECT_EQ(t.advance(0, seg), 0);
  EXPECT_EQ(t.advance(-5, seg), 0);
  EXPECT_EQ(t.position(), 0);
}

TEST(Transport, CallLongerThanLoopCapsAtTwoSegments) {
  Transport t(48000);
  ASSERT_TRUE(t.setLoop(0, 100, true));
  t.play();
  Transport::Segment seg[2] = {};
  ASSERT_EQ(t.advance(500, seg), 2);
  EXPECT_EQ(seg[0].length, 100);
  EXPECT_EQ(seg[1].length, 100);
  EXPECT_EQ(seg[1].bufferOffset, 100);
}

TEST(Transport, StopReturnsToLoopStartOrZero) {
  Transport t(48000);
  t.setPosition(500);
  t.play();
  t.stop();
  EXPECT_FALSE(t.isPlaying());
  EXPECT_EQ(t.position(), 0);
  ASSERT_TRUE(t.setLoop(200, 400, true));
  t.setPosition(300);
  t.stop();
  EXPECT_EQ(t.position(), 200);
}

TEST(Transport, RejectsBadBpm) {
  Transport t(48000);
  EXPECT_FALSE(t.setBpm(0));
  EXPECT_FALSE(t.setBpm(-5));
  EXPECT_FALSE(t.setBpm(1000));
  EXPECT_DOUBLE_EQ(t.bpm(), 120.0);
  EXPECT_TRUE(t.setBpm(20));
  EXPECT_TRUE(t.setBpm(999));
}

TEST(Transport, RejectsBadLoop) {
  Transport t(48000);
  EXPECT_FALSE(t.setLoop(100, 100, true));
  EXPECT_FALSE(t.setLoop(100, 50, true));
  EXPECT_FALSE(t.setLoop(-1, 50, true));
}

TEST(Transport, FramesPerBeat) {
  Transport t(48000);
  EXPECT_DOUBLE_EQ(t.framesPerBeat(), 24000.0);
}
