import Foundation
import Testing

@testable import FourierEngine

struct WindSessionTests {
  private let indexID = "IDX:CSI300"
  private let stockID = "CN:600519.SH"
  private let from = "2024-01-02"
  private let through = "2024-01-03"

  private func withSession(
    slowLogin: Bool = false, _ test: (NativeWindSession, NativeStore, URL) async throws -> Void
  ) async throws {
    let fm = FileManager.default
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    let worker = folder.appendingPathComponent("worker")
    let program = #"""
      #!/usr/bin/perl
      use strict;
      use warnings;
      use JSON::PP;
      use FindBin;
      $| = 1;
      exit 2 unless $ARGV[0] eq '--wind-worker';
      while (<STDIN>) {
        my $r = decode_json($_);
        open my $log, '>>', "$FindBin::Bin/calls" or die $!;
        print {$log} encode_json({%$r, pid=>$$}), "\n";
        close $log;
        my $op = $r->{op};
        my $res;
        if ($op eq 'start') {
          sleep 15 if -e "$FindBin::Bin/stall" && !$r->{present};
          $res = {errorCode=>0};
        } elsif ($op eq 'isconnected') {
          $res = {connected=>JSON::PP::true};
        } else {
          my @fields = split /,/, $r->{fields};
          my @times = ('2024/01/02 00:00:00', '2024/01/03 00:00:00');
          my @rows;
          if ($op eq 'wsd' && $r->{end} eq '2024-01-10') {
            @times = map {"2024-01-$_"} qw(02 03 04 05 08 09 10);
            for my $j (0..6) {
              my %values = (open=>200+$j, high=>250+$j, low=>180+$j, close=>201+$j,
                            volume=>1000+$j, amt=>3000+$j, adjfactor=>0.5+$j);
              push @rows, [map {"$values{$_}"} @fields];
            }
            if (-e "$FindBin::Bin/columns") {
              my @transpose;
              for my $f (0..$#fields) { push @transpose, [map {$_->[$f]} @rows]; }
              @rows = @transpose;
            }
          } elsif ($op eq 'wsd' && $r->{fields} eq 'close') {
            @rows = ([''], ['--']);
          } elsif ($op eq 'wsd') {
            my @ticks = ({open=>'9', high=>'13', low=>'7', close=>'11', volume=>'205', amt=>'2001', adjfactor=>'0.5'},
                         {open=>'10', high=>'14', low=>'8', close=>'12', volume=>'307', amt=>'3510', adjfactor=>'2.25'});
            @rows = map { my $tick = $_; [map {$tick->{$_}} @fields] } @ticks;
          } elsif ($op eq 'wsq') {
            my %values = (rt_date=>'20240103', rt_time=>'09:05:07', rt_open=>'19',rt_high=>'23',
                          rt_low=>'18', rt_last=>'21', rt_pre_close=>'20.5', rt_vol=>'300', rt_amt=>'6043');
            @rows = ([map {$values{$_}} @fields]);
            @times = ();
          } elsif ($r->{fields} eq 'stm_issuingdate') {
            @rows = ([$r->{options} eq 'rptDate=20230930' ? '2023/10/27' : '1900/01/01']);
            @times = ();
          } else {
            @rows = (['Kweichow Moutai', '20010827', 'CNY']);
            @times = ();
          }
          $res = {errorCode=>0, fields=>[map {uc $_} @fields], times=>\@times, data=>\@rows};
        }
        print "FOURIER_REPLY=", encode_json({token=>$r->{token}, data=>$res}), "\n";
      }
      """#
    try program.write(to: worker, atomically: false, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
    var cfg = try NativeConfig(resources: repo).defaults
    var sync = try #require(cfg["sync"] as? StoreRow)
    sync["wind_timeout"] = slowLogin ? 1 : 10
    sync["wind_login_seconds"] = 2
    cfg["sync"] = sync
    if slowLogin { try Data().write(to: folder.appendingPathComponent("stall")) }
    let store = try NativeStore(root: folder, resources: repo, config: cfg)
    defer { store.close() }
    let session = try NativeWindSession(executable: worker, resources: repo, config: cfg)
    defer { session.close() }
    try await test(session, store, folder.appendingPathComponent("calls"))
  }

  private func requests(_ path: URL) throws -> [StoreRow] {
    try String(contentsOf: path, encoding: .utf8).split(separator: "\n").map {
      try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? StoreRow)
    }
  }

  @Test func reusedLoginQuoteAndEmptyHistoryProbe() async throws {
    try await withSession { session, store, log in
      let probe = try #require(
        try await session.fetch(
          store: store, id: indexID, action: "probe", start: from, end: through) as? StoreRow)
      #expect(probe["close"] is NSNull)
      let quote = try #require(probe["quote"] as? StoreRow)
      #expect(quote["price"] as? Double == 21)
      #expect(quote["previous"] as? Double == 20.5)
      #expect(quote["time"] as? String == "2024-01-03 09:05:07")
      let separate = try #require(
        try await session.fetch(
          store: store, id: indexID, action: "quote", start: from, end: through) as? StoreRow)
      #expect(separate["time"] as? String == quote["time"] as? String)
      let calls = try requests(log)
      #expect(
        calls.compactMap { $0["op"] as? String } == ["start", "wsd", "wsq", "isconnected", "wsq"])
      #expect(Set(calls.compactMap { $0["pid"] as? Int }).count == 1)
      #expect(calls.first?["present"] as? Bool == true)
      let usage = try store.rows("SELECT * FROM source_usage WHERE source='windpy' ORDER BY rowid")
      let wsd = try #require(usage.first { $0["endpoint"] as? String == "wsd" })
      #expect(wsd["ok"] as? Int == 0 && wsd["fields"] as? Int == 1 && wsd["rows"] as? Int == 0)
      #expect((wsd["message"] as? String)?.contains("字段全部为空") == true)
      let wsq = usage.filter { $0["endpoint"] as? String == "wsq" }
      #expect(wsq.count == 2)
      #expect(
        wsq.allSatisfy {
          $0["ok"] as? Int == 1 && $0["fields"] as? Int == 4 && $0["rows"] as? Int == 1
        })
    }
  }

  @Test func historyFactorsLiveProfileAndReportingPeriods() async throws {
    try await withSession { session, store, log in
      func run(_ action: String, _ id: String) async throws -> Any {
        try await session.fetch(store: store, id: id, action: action, start: from, end: through)
      }
      let history = try #require(try await run("history", stockID) as? StoreRow)
      let rows = try #require(history["rows"] as? [StoreRow])
      #expect(rows.compactMap { $0["date"] as? String } == [from, through])
      #expect(rows.compactMap { $0["factor"] as? Double } == [0.5, 2.25])
      #expect(rows.compactMap { $0["high"] as? Double } == [13, 14])
      #expect(rows.compactMap { $0["low"] as? Double } == [7, 8])
      #expect(rows.compactMap { $0["amount"] as? Double } == [2001, 3510])
      let index = try #require(try await run("history", indexID) as? StoreRow)
      #expect((index["rows"] as? [StoreRow])?.compactMap { $0["factor"] as? Double } == [1, 1])
      let factors = try #require(try await run("factors", stockID) as? [StoreRow])
      #expect(factors.compactMap { $0["factor"] as? Double } == [0.5, 2.25])
      let live = try #require(try await run("live", stockID) as? [StoreRow])
      #expect(live.first?["time"] as? String == "2024-01-03 09:05")
      #expect(live.first?["high"] as? Double == 23 && live.first?["low"] as? Double == 18)
      let profile = try #require(try await run("profile", stockID) as? StoreRow)
      #expect(profile["name"] as? String == "Kweichow Moutai")
      #expect(profile["list_date"] as? String == "2001-08-27")
      #expect(profile["currency"] as? String == "CNY")
      let events = try #require(try await run("earnings", stockID) as? [StoreRow])
      #expect(events.count == 1)
      #expect(events.first?["period"] as? String == "2023-09-30")
      #expect(events.first?["announce_date"] as? String == "2023-10-27")
      let calls = try requests(log)
      let reports = calls.filter { $0["fields"] as? String == "stm_issuingdate" }
      #expect(reports.count == 8)
      #expect(reports.first?["options"] as? String == "rptDate=20220331")
      #expect(reports.last?["options"] as? String == "rptDate=20231231")
      let usage = try store.rows("SELECT * FROM source_usage WHERE source='windpy' ORDER BY rowid")
      #expect(usage.filter { $0["endpoint"] as? String == "start" }.count == 1)
      #expect(usage.filter { $0["endpoint"] as? String == "wss" }.count == 9)
      #expect(
        usage.filter { $0["endpoint"] as? String == "wsd" }.compactMap { $0["fields"] as? Int } == [
          7, 6, 1,
        ])
      #expect(usage.allSatisfy { $0["ok"] as? Int == 1 })
    }
  }

  @Test func nonsymmetricSquareHistoryMatchesIndependentField() async throws {
    try await withSession { session, store, log in
      for columnsFirst in [false, true] {
        if columnsFirst {
          try Data().write(to: log.deletingLastPathComponent().appendingPathComponent("columns"))
        }
        let result = try #require(
          try await session.fetch(
            store: store, id: stockID, action: "history",
            start: from, end: "2024-01-10") as? StoreRow)
        let rows = try #require(result["rows"] as? [StoreRow])
        #expect(rows.count == 7)
        #expect(rows.compactMap { $0["open"] as? Double } == (200...206).map(Double.init))
        #expect(rows.compactMap { $0["low"] as? Double } == (180...186).map(Double.init))
        #expect(rows.compactMap { $0["close"] as? Double } == (201...207).map(Double.init))
        #expect(rows.compactMap { $0["factor"] as? Double } == (0...6).map { Double($0) + 0.5 })
      }
      let history = try requests(log).filter { $0["op"] as? String == "wsd" }
      #expect(history.count == 4)
      #expect(
        history.compactMap { $0["fields"] as? String }.filter { !$0.contains(",") }.count == 2)
    }
  }

  @Test func loginTimeoutCooldownAndExplicitProbe() async throws {
    try await withSession(slowLogin: true) { session, store, log in
      func fetch(_ action: String) async throws -> Any {
        try await session.fetch(
          store: store, id: indexID, action: action, start: from, end: through)
      }
      await #expect(throws: EngineFailure.self) { try await fetch("quote") }
      #expect(try requests(log).count == 1)
      do {
        _ = try await fetch("quote")
        Issue.record("普通报价应遵守认证冷却期")
      } catch { #expect(error.localizedDescription.contains("尚未认证")) }
      #expect(try requests(log).count == 1)
      _ = try await fetch("probe")
      let starts = try requests(log).filter { $0["op"] as? String == "start" }
      #expect(starts.compactMap { $0["present"] as? Bool } == [false, true])
      #expect(Set(starts.compactMap { $0["pid"] as? Int }).count == 2)
      _ = try await fetch("quote")
      let usage = try store.rows(
        "SELECT ok FROM source_usage WHERE source='windpy' AND endpoint='start' ORDER BY rowid")
      #expect(usage.compactMap { $0["ok"] as? Int } == [0, 1])
    }
  }
}
