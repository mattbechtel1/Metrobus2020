# Builds bus arrival predictions from WMATA's GTFS-Realtime trip updates feed,
# in the shape of WMATA's jPredictions endpoint, which the frontend expects.
# jPredictions has returned errors for every stop since around December 9, 2026.
module BusPredictions
  Scheduled = Transit_realtime::TripDescriptor::ScheduleRelationship
  StopStatus = Transit_realtime::TripUpdate::StopTimeUpdate::ScheduleRelationship

  module_function

  # Groups a feed's upcoming arrivals by stop: { stop_id => [arrival, ...] }
  def by_stop(feed, now: Time.now.to_i)
    arrivals = Hash.new { |hash, stop_id| hash[stop_id] = [] }

    feed.entity.each do |entity|
      update = entity.trip_update
      next if update.nil? || update.trip.schedule_relationship == Scheduled::CANCELED

      trip = update.trip
      update.stop_time_update.each do |stop|
        next if stop.schedule_relationship == StopStatus::SKIPPED

        time = (stop.arrival || stop.departure)&.time.to_i
        next if time < now

        arrivals[stop.stop_id] << {
          "route" => trip.route_id,
          "direction" => trip.direction_id.to_s,
          "trip" => trip.trip_id,
          "start" => trip.start_time,
          "time" => time
        }
      end
    end

    arrivals
  end

  # schedule is the stop's jStopSchedule response, which supplies the stop name
  # and direction names that the realtime feed lacks
  def for_stop(arrivals, schedule, now: Time.now.to_i)
    scheduled = Array(schedule["ScheduleArrivals"])
    upcoming = arrivals.select { |arrival| arrival["time"] >= now }.sort_by { |arrival| arrival["time"] }

    {
      "StopName" => schedule.dig("Stop", "Name"),
      "Predictions" => upcoming.map do |arrival|
        {
          "RouteID" => arrival["route"],
          "DirectionText" => direction_text(arrival, scheduled),
          "DirectionNum" => arrival["direction"],
          "Minutes" => (arrival["time"] - now) / 60,
          "TripID" => arrival["trip"]
        }
      end
    }
  end

  # The two sources use different trip ids, so trips are matched by route,
  # direction and start time. Without a match, the destination is only given if
  # every scheduled trip on that route and direction shares it.
  def direction_text(arrival, scheduled)
    candidates = scheduled.select do |trip|
      trip["RouteID"] == arrival["route"] && trip["DirectionNum"].to_s == arrival["direction"]
    end
    start = clock_time(arrival["start"])
    same_trip = candidates.select { |trip| start && clock_time(trip["StartTime"].to_s.split("T").last) == start }
    candidates = same_trip if same_trip.any?

    direction = candidates.first&.fetch("TripDirectionText", nil).to_s.capitalize
    headsigns = candidates.map { |trip| trip["TripHeadsign"] }.compact.uniq
    return direction unless headsigns.one?

    "#{direction} to #{headsigns.first.split.map(&:capitalize).join(' ')}"
  end

  # GTFS counts past midnight ("25:30:00"), the schedule wraps ("01:30:00")
  def clock_time(time)
    hours, minutes = time.to_s.split(":").map(&:to_i)
    [hours % 24, minutes] if minutes
  end
end
