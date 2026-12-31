require 'test_helper'

class MetroControllerTest < ActionDispatch::IntegrationTest
  test "should get buses" do
    get metro_busstops_url
    assert_response :success
  end

  test "should get bus" do
    get metro_busstop_url
    assert_response :success
  end

  test "should get stations" do
    get metro_stations_url
    assert_response :success
  end

  test "station predictions include alerts for the lines serving the station" do
    code = "TEST#{Process.pid}"
    cache = MetroController::CACHE
    trains = [{ "Line" => "BL" }, { "Line" => "OR" }, { "Line" => "BL" }, { "Line" => "No" }]
    cache.setex("dc-station-#{code}", 60, { "Trains" => trains }.to_json)
    original = %w[BLUE ORANGE].to_h { |line| [line, cache.lrange("dc-alert-#{line}", 0, -1)] }
    cache.del("dc-alert-BLUE", "dc-alert-ORANGE")
    cache.rpush("dc-alert-BLUE", ["Blue delay", "Shared alert"])
    cache.rpush("dc-alert-ORANGE", ["Shared alert"])

    get "/metro/station/#{code}"

    assert_response :success
    json = response.parsed_body
    assert_equal 4, json["Trains"].size
    assert_equal ["Blue delay", "Shared alert"], json["alerts"]
  ensure
    cache.del("dc-station-#{code}", "dc-alert-BLUE", "dc-alert-ORANGE")
    original&.each { |line, alerts| cache.rpush("dc-alert-#{line}", alerts) if alerts.any? }
  end

  test "bus alerts are cached whatever their entity id looks like" do
    cache = MetroController::CACHE
    routes = %w[UUID NUMERIC].map { |name| "TEST#{name}#{Process.pid}" }
    ids = ["3da29c49-a4e6-489a-92df-f47dd8297371", "12345"]
    bus_feed = alert_feed(ids.zip(routes))
    rail_feed = alert_feed([])
    refreshed_ttl = cache.ttl("dc-alert-times")
    cache.del("dc-alert-times")

    with_fetched_data(
      MetroController::BUS_ALERTS_URL => bus_feed,
      MetroController::RAIL_ALERTS_URL => rail_feed
    ) { get metro_alerts_url }

    assert_response :success
    routes.each do |route|
      assert_equal ["#{route} detour"], cache.lrange("dc-alert-#{route}", 0, -1)
    end
  ensure
    cache.del("dc-alert-times", *routes.map { |route| "dc-alert-#{route}" })
    cache.setex("dc-alert-times", refreshed_ttl, true) if refreshed_ttl&.positive?
  end

  test "bus stop predictions come from the trip updates feed" do
    feed = trip_updates_feed(stop_id: "TEST1", time: Time.now.to_i + 630)
    schedule = {
      "Stop" => { "Name" => "Test St" },
      "ScheduleArrivals" => [{ "RouteID" => "D10", "DirectionNum" => "0", "StartTime" => "2026-12-31T01:35:00",
                               "TripDirectionText" => "EAST", "TripHeadsign" => "SOUTHERN AV" }]
    }

    stop = get_bus_stop("TEST1", feed, schedule)

    assert_equal "Test St", stop["StopName"]
    assert_equal 1, stop["Predictions"].size
    prediction = stop["Predictions"].first
    assert_equal ["D10", "East to Southern Av", "trip-1"], prediction.values_at("RouteID", "DirectionText", "TripID")
    assert_equal 10, prediction["Minutes"]
  end

  test "a stop with no upcoming buses has empty predictions" do
    feed = trip_updates_feed(stop_id: "OTHER", time: Time.now.to_i + 600)

    stop = get_bus_stop("TEST1", feed, { "Stop" => { "Name" => "Test St" }, "ScheduleArrivals" => [] })

    assert_equal [], stop["Predictions"]
  end

  test "an unknown bus stop returns WMATA's message" do
    feed = trip_updates_feed(stop_id: "OTHER", time: Time.now.to_i + 600)

    assert_equal({ "Message" => "Stop Id invalid" }, get_bus_stop("TEST1", feed, { "Message" => "Stop Id invalid" }))
  end

  test "an unreadable or empty trip updates feed returns a message" do
    ['{"message":"Access denied"}', ""].each do |feed|
      stop = get_bus_stop("TEST1", feed, { "Stop" => {}, "ScheduleArrivals" => [] })
      assert_equal "Bus predictions are currently unavailable.", stop["Message"]
    end
  end

  private

  # Requests a bus stop using canned WMATA responses and clean bus caches
  def get_bus_stop(stop_id, feed, schedule)
    keys = ["dc-bus-arrivals", "dc-bus-arrivals-fresh", "dc-stop-schedule-#{stop_id}"]
    MetroController::CACHE.del(*keys)
    with_fetched_data(
      MetroController::BUS_TRIP_UPDATES_URL => feed,
      MetroController::BUS_STOP_SCHEDULE_URL => schedule.to_json
    ) { get "/metro/busstop/#{stop_id}" }

    assert_response :success
    response.parsed_body["stop"]
  ensure
    MetroController::CACHE.del(*keys)
  end

  def trip_updates_feed(stop_id:, time:)
    Transit_realtime::FeedMessage.new(
      header: { gtfs_realtime_version: "2.0" },
      entity: [{
        id: "1",
        trip_update: {
          trip: { trip_id: "trip-1", route_id: "D10", direction_id: 0, start_time: "25:35:00" },
          stop_time_update: [{ stop_id: stop_id, arrival: { time: time } }]
        }
      }]
    ).encode
  end

  # Encodes a GTFS-RT alert feed from [entity id, route id] pairs
  def alert_feed(alerts)
    Transit_realtime::FeedMessage.new(
      header: { gtfs_realtime_version: "2.0" },
      entity: alerts.map do |id, route|
        {
          id: id,
          alert: {
            informed_entity: [{ route_id: route }],
            header_text: { translation: [{ text: "#{route} detour" }] }
          }
        }
      end
    ).encode
  end

  # Replaces MetroController's WMATA requests with canned responses, keyed by URL
  def with_fetched_data(responses)
    original = MetroController.instance_method(:fetch_data)
    MetroController.define_method(:fetch_data) { |url, _body| responses.fetch(url) }
    yield
  ensure
    MetroController.define_method(:fetch_data, original)
    MetroController.send(:private, :fetch_data)
  end

end
