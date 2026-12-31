require 'test_helper'

class BusPredictionsTest < ActiveSupport::TestCase
  NOW = 1_798_700_000

  test "by_stop leaves out skipped stops, past arrivals and canceled trips" do
    canceled = Transit_realtime::TripDescriptor::ScheduleRelationship::CANCELED
    skipped = Transit_realtime::TripUpdate::StopTimeUpdate::ScheduleRelationship::SKIPPED
    feed = feed_with(
      [{ trip_id: "running" }, [
        { stop_id: "past", arrival: { time: NOW - 60 } },
        { stop_id: "skipped", schedule_relationship: skipped },
        { stop_id: "arrives", arrival: { time: NOW + 60 } },
        { stop_id: "departs", departure: { time: NOW + 90 } }
      ]],
      [{ trip_id: "canceled", schedule_relationship: canceled }, [{ stop_id: "arrives", arrival: { time: NOW + 60 } }]]
    )

    arrivals = BusPredictions.by_stop(feed, now: NOW)

    assert_equal %w[arrives departs], arrivals.keys
    assert_equal ["running"], arrivals["arrives"].map { |arrival| arrival["trip"] }
  end

  test "predictions are sorted by time in whole minutes, without buses that have passed" do
    arrivals = [arrival(time: NOW + 599), arrival(time: NOW + 61), arrival(time: NOW - 1)]

    predictions = BusPredictions.for_stop(arrivals, {}, now: NOW)["Predictions"]

    assert_equal [1, 9], predictions.map { |prediction| prediction["Minutes"] }
  end

  test "destination comes from the scheduled trip with the same start time" do
    schedule = [scheduled("SEVEN CORNERS", "01:10:00"), scheduled("BALLSTON", "01:30:00")]

    assert_equal "West to Ballston", BusPredictions.direction_text(arrival(start: "25:30:00"), schedule)
  end

  test "destination is left out when it is ambiguous" do
    schedule = [scheduled("SEVEN CORNERS", "01:10:00"), scheduled("BALLSTON", "01:30:00")]

    assert_equal "West", BusPredictions.direction_text(arrival(start: "02:00:00"), schedule)
    assert_equal "", BusPredictions.direction_text(arrival, [])
  end

  private

  def arrival(time: NOW + 60, start: "10:00:00")
    { "route" => "A58", "direction" => "1", "trip" => "trip-1", "start" => start, "time" => time }
  end

  def scheduled(headsign, start)
    { "RouteID" => "A58", "DirectionNum" => "1", "StartTime" => "2026-12-31T#{start}",
      "TripDirectionText" => "WEST", "TripHeadsign" => headsign }
  end

  def feed_with(*updates)
    Transit_realtime::FeedMessage.new(
      header: { gtfs_realtime_version: "2.0" },
      entity: updates.each_with_index.map do |(trip, stops), index|
        { id: index.to_s, trip_update: { trip: trip, stop_time_update: stops } }
      end
    )
  end
end
