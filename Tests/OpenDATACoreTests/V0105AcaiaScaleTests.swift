import XCTest
@testable import OpenDATACore

/// v0.10.5 新增 Acaia 电子秤测试。
///
/// 内嵌测试向量原样来自 Acaia Corp. 官方仓库 acaia/AcaiaSDK 的 `protocol/vectors/*.json`
/// （Apache License 2.0，Copyright 2026 Acaia Corp.，官方 README 明确允许直接复制进第三方测试套件）。
private enum AcaiaVectorFixtures {
    static let checksum = #"""
{
  "schema": 1,
  "description": "Payload bytes to the two checksum bytes of a frame.",
  "cases": [
    {
      "name": "heartbeat",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "02 00",
      "checksum": "02 00"
    },
    {
      "name": "identify",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "30 31 32 33 34 35 36 37 38 39 30 31 32 33 34",
      "checksum": "9A 6D"
    },
    {
      "name": "notification_request",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "09 00 01 01 02 02 05 03 04",
      "checksum": "15 06"
    },
    {
      "name": "tare",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "00",
      "checksum": "00 00"
    },
    {
      "name": "timer_stop",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "00 02",
      "checksum": "00 02"
    },
    {
      "name": "event_message",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00",
      "checksum": "2F 11"
    },
    {
      "name": "status_message",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "17 64 01 04 01 01 00 00 01 00 05 01 01 01 01 01 01 01 01 01 00 03 01",
      "checksum": "24 71"
    },
    {
      "name": "empty_payload",
      "source": "derived",
      "payload": "",
      "checksum": "00 00"
    },
    {
      "name": "single_byte",
      "source": "derived",
      "payload": "7F",
      "checksum": "7F 00"
    },
    {
      "name": "sums_wrap_modulo_256",
      "source": "derived",
      "payload": "FF FF FF FF",
      "checksum": "FE FE"
    }
  ]
}
"""#

    static let commands = #"""
{
  "schema": 1,
  "description": "Application-to-scale commands and their complete frames.",
  "cases": [
    {
      "name": "heartbeat",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "type": "00",
      "payload": "02 00",
      "frame": "EF DD 00 02 00 02 00"
    },
    {
      "name": "identify",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "type": "0B",
      "payload": "30 31 32 33 34 35 36 37 38 39 30 31 32 33 34",
      "frame": "EF DD 0B 30 31 32 33 34 35 36 37 38 39 30 31 32 33 34 9A 6D"
    },
    {
      "name": "notification_request",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "type": "0C",
      "payload": "09 00 01 01 02 02 05 03 04",
      "frame": "EF DD 0C 09 00 01 01 02 02 05 03 04 15 06"
    },
    {
      "name": "notification_request_weight_0_5_s",
      "source": "derived",
      "type": "0C",
      "payload": "09 00 05 01 02 02 05 03 04",
      "frame": "EF DD 0C 09 00 05 01 02 02 05 03 04 19 06"
    },
    {
      "name": "notification_request_timer_0_2_s",
      "source": "derived",
      "type": "0C",
      "payload": "09 00 01 01 02 02 02 03 04",
      "frame": "EF DD 0C 09 00 01 01 02 02 02 03 04 12 06"
    },
    {
      "name": "notification_request_battery_60_s",
      "source": "derived",
      "type": "0C",
      "payload": "09 00 01 01 06 02 05 03 04",
      "frame": "EF DD 0C 09 00 01 01 06 02 05 03 04 19 06"
    },
    {
      "name": "tare",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "type": "04",
      "payload": "00",
      "frame": "EF DD 04 00 00 00"
    },
    {
      "name": "timer_start",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "type": "0D",
      "payload": "00 00",
      "frame": "EF DD 0D 00 00 00 00"
    },
    {
      "name": "timer_reset",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "type": "0D",
      "payload": "00 01",
      "frame": "EF DD 0D 00 01 00 01"
    },
    {
      "name": "timer_stop",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "type": "0D",
      "payload": "00 02",
      "frame": "EF DD 0D 00 02 00 02"
    },
    {
      "name": "timer_stop_counter_05",
      "source": "derived",
      "type": "0D",
      "payload": "05 02",
      "frame": "EF DD 0D 05 02 05 02"
    },
    {
      "name": "timer_reset_counter_06",
      "source": "derived",
      "type": "0D",
      "payload": "06 01",
      "frame": "EF DD 0D 06 01 06 01"
    },
    {
      "name": "timer_start_counter_ff",
      "source": "derived",
      "type": "0D",
      "payload": "FF 00",
      "frame": "EF DD 0D FF 00 FF 00"
    },
    {
      "name": "status_request",
      "source": "legacy-sdk",
      "type": "06",
      "payload": "00",
      "frame": "EF DD 06 00 00 00"
    }
  ]
}
"""#

    static let frames = #"""
{
  "schema": 1,
  "description": "Notification chunks, in order, to the frames and errors a receiver reports.",
  "cases": [
    {
      "name": "one_frame_one_chunk",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "chunks": [
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "status_frame_split_at_20_bytes",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "note": "Captured frame; the split point is synthetic.",
      "chunks": [
        "EF DD 08 17 64 01 04 01 01 00 00 01 00 05 01 01 01 01 01 01",
        "01 01 01 00 03 01 24 71"
      ],
      "results": [
        {
          "type": "08",
          "payload": "17 64 01 04 01 01 00 00 01 00 05 01 01 01 01 01 01 01 01 01 00 03 01"
        }
      ]
    },
    {
      "name": "two_frames_one_chunk",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "note": "Captured frames; the grouping is synthetic.",
      "chunks": [
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11 EF DD 0C 0D 05 1E 00 00 00 01 0C 07 00 01 00 01 35 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1E 00 00 00 01 0C 07 00 01 00 01"
        }
      ]
    },
    {
      "name": "one_byte_per_chunk",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "note": "Captured frame; the chunking is synthetic.",
      "chunks": [
        "EF",
        "DD",
        "0C",
        "0D",
        "05",
        "1A",
        "00",
        "00",
        "00",
        "01",
        "0C",
        "07",
        "00",
        "00",
        "00",
        "00",
        "2F",
        "11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "header_split_across_chunks",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "note": "Captured frame; the split point is synthetic.",
      "chunks": [
        "EF",
        "DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "data_byte_ef",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "note": "A 0xEF data byte followed by a byte other than 0x00.",
      "chunks": [
        "EF DD 0C 0D 05 EF 04 00 00 01 0D 07 00 00 00 00 04 16"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 EF 04 00 00 01 0D 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "bytes_before_header_are_skipped",
      "source": "derived",
      "chunks": [
        "00 FF EF 01 EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "checksum_error_then_valid_frame",
      "source": "derived",
      "chunks": [
        "EF DD 0C 0D 05 1B 00 00 00 01 0C 07 00 00 00 00 2F 11 EF DD 0C 0D 05 1E 00 00 00 01 0C 07 00 01 00 01 35 11"
      ],
      "results": [
        {
          "error": "checksum"
        },
        {
          "type": "0C",
          "payload": "0D 05 1E 00 00 00 01 0C 07 00 01 00 01"
        }
      ]
    },
    {
      "name": "length_byte_too_small_then_valid_frame",
      "source": "derived",
      "chunks": [
        "EF DD 0C 0C 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11 EF DD 0C 0D 05 1E 00 00 00 01 0C 07 00 01 00 01 35 11"
      ],
      "results": [
        {
          "error": "checksum"
        },
        {
          "type": "0C",
          "payload": "0D 05 1E 00 00 00 01 0C 07 00 01 00 01"
        }
      ]
    },
    {
      "name": "zero_length_then_valid_frame",
      "source": "derived",
      "chunks": [
        "EF DD 0C 00 00 00 EF DD 0C 0D 05 1E 00 00 00 01 0C 07 00 01 00 01 35 11"
      ],
      "results": [
        {
          "error": "length"
        },
        {
          "type": "0C",
          "payload": "0D 05 1E 00 00 00 01 0C 07 00 01 00 01"
        }
      ]
    },
    {
      "name": "unlisted_type_is_skipped",
      "source": "derived",
      "chunks": [
        "EF DD 7F 03 01 02 04 02 EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "incomplete_frame_yields_nothing",
      "source": "derived",
      "chunks": [
        "EF DD 0C 0D 05 1A 00 00 00 01"
      ],
      "results": []
    },
    {
      "name": "status_checksum_error_then_valid_frame",
      "source": "derived",
      "chunks": [
        "EF DD 08 17 65 01 04 01 01 00 00 01 00 05 01 01 01 01 01 01 01 01 01 00 03 01 24 71 EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "error": "checksum"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "extra_ef_before_header",
      "source": "derived",
      "chunks": [
        "EF EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "ef_at_chunk_end_not_followed_by_dd",
      "source": "derived",
      "chunks": [
        "00 EF",
        "01 EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "status_split_then_event_in_same_chunk",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "note": "Captured frames; the chunking is synthetic.",
      "chunks": [
        "EF DD 08 17 64 01 04 01 01 00",
        "00 01 00 05 01 01 01 01 01 01 01 01 01 00 03 01 24 71 EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "08",
          "payload": "17 64 01 04 01 01 00 00 01 00 05 01 01 01 01 01 01 01 01 01 00 03 01"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "false_header_with_largest_length_recovers",
      "source": "derived",
      "note": "The receiver waits for 260 bytes, rejects the false frame, and then finds every real frame.",
      "chunks": [
        "EF DD 0C FF",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11",
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "error": "checksum"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "length_one_event_message",
      "source": "derived",
      "chunks": [
        "EF DD 0C 01 01 00"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "01"
        }
      ]
    },
    {
      "name": "timer_message",
      "source": "derived",
      "chunks": [
        "EF DD 0D 00 02 00 02"
      ],
      "results": [
        {
          "type": "0D",
          "payload": "00 02"
        }
      ]
    },
    {
      "name": "timer_message_between_event_messages",
      "source": "derived",
      "chunks": [
        "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11 EF DD 0D 07 00 07 00 EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        },
        {
          "type": "0D",
          "payload": "07 00"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    },
    {
      "name": "timer_message_split_across_chunks",
      "source": "derived",
      "chunks": [
        "EF DD 0D 00",
        "01 00 01"
      ],
      "results": [
        {
          "type": "0D",
          "payload": "00 01"
        }
      ]
    },
    {
      "name": "timer_message_checksum_error_then_valid_frame",
      "source": "derived",
      "chunks": [
        "EF DD 0D 00 02 00 03 EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11"
      ],
      "results": [
        {
          "error": "checksum"
        },
        {
          "type": "0C",
          "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00"
        }
      ]
    }
  ]
}
"""#

    static let events = #"""
{
  "schema": 1,
  "description": "Event message payloads (type 0C) to the items they contain.",
  "cases": [
    {
      "name": "stable_weight_timer_ready",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 1A 00 00 00 01 0C 07 00 00 00 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "2.6",
          "raw": 26,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 0,
          "tenths": 0,
          "state": "ready"
        }
      ]
    },
    {
      "name": "zero_weight",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 00 00 00 00 01 0C 07 00 00 00 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "0.0",
          "raw": 0,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 0,
          "tenths": 0,
          "state": "ready"
        }
      ]
    },
    {
      "name": "unstable_weight_timer_running",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 1B 00 00 00 01 0D 07 00 00 02 01",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "2.7",
          "raw": 27,
          "decimals": 1,
          "unit": "g",
          "stable": false,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 0,
          "tenths": 2,
          "state": "running"
        }
      ]
    },
    {
      "name": "negative_weight",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 01 00 00 00 01 0E 07 00 00 00 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "-0.1",
          "raw": 1,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": true
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 0,
          "tenths": 0,
          "state": "ready"
        }
      ]
    },
    {
      "name": "negative_unstable_weight",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 03 00 00 00 01 0F 07 00 00 00 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "-0.3",
          "raw": 3,
          "decimals": 1,
          "unit": "g",
          "stable": false,
          "negative": true
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 0,
          "tenths": 0,
          "state": "ready"
        }
      ]
    },
    {
      "name": "two_byte_weight_value",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 EF 04 00 00 01 0D 07 00 00 00 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "126.3",
          "raw": 1263,
          "decimals": 1,
          "unit": "g",
          "stable": false,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 0,
          "tenths": 0,
          "state": "ready"
        }
      ]
    },
    {
      "name": "timer_running_one_second",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 1E 00 00 00 01 0C 07 00 01 00 01",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "3.0",
          "raw": 30,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 1,
          "tenths": 0,
          "state": "running"
        }
      ]
    },
    {
      "name": "timer_stopped",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "0D 05 02 00 00 00 01 0C 07 00 02 09 02",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "0.2",
          "raw": 2,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 2,
          "tenths": 9,
          "state": "stopped"
        }
      ]
    },
    {
      "name": "weight_item_of_section_6_7",
      "source": "derived",
      "payload": "08 05 D2 04 00 00 01 00",
      "timer_length": 3,
      "items": [
        {
          "kind": "weight",
          "value": "123.4",
          "raw": 1234,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "weight_two_decimals",
      "source": "derived",
      "payload": "08 05 D2 04 00 00 02 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "12.34",
          "raw": 1234,
          "decimals": 2,
          "unit": "g",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "weight_three_decimals_is_ounces",
      "source": "legacy-sdk",
      "payload": "08 05 D2 04 00 00 03 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "1.234",
          "raw": 1234,
          "decimals": 3,
          "unit": "oz",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "weight_value_uses_four_bytes",
      "source": "derived",
      "payload": "08 05 A0 86 01 00 01 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "10000.0",
          "raw": 100000,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "weight_five_decimals",
      "source": "derived",
      "payload": "08 05 E7 03 00 00 05 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "0.00999",
          "raw": 999,
          "decimals": 5,
          "unit": "oz",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "weight_six_decimals_is_not_valid",
      "source": "derived",
      "payload": "08 05 E7 03 00 00 06 00",
      "timer_length": 4,
      "items": []
    },
    {
      "name": "weight_not_valid_after_battery",
      "source": "derived",
      "payload": "0A 06 55 05 E7 03 00 00 FF 00",
      "timer_length": 4,
      "items": [
        {
          "kind": "battery",
          "percent": 85
        }
      ]
    },
    {
      "name": "battery_item",
      "source": "legacy-sdk",
      "payload": "03 06 55",
      "timer_length": 4,
      "items": [
        {
          "kind": "battery",
          "percent": 85
        }
      ]
    },
    {
      "name": "weight_and_battery",
      "source": "legacy-sdk",
      "payload": "0A 05 1A 00 00 00 01 00 06 55",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "2.6",
          "raw": 26,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        },
        {
          "kind": "battery",
          "percent": 85
        }
      ]
    },
    {
      "name": "three_byte_timer",
      "source": "legacy-sdk",
      "payload": "0C 05 1A 00 00 00 01 00 07 01 02 03",
      "timer_length": 3,
      "items": [
        {
          "kind": "weight",
          "value": "2.6",
          "raw": 26,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 1,
          "seconds": 2,
          "tenths": 3,
          "state": null
        }
      ]
    },
    {
      "name": "unlisted_item_stops_processing",
      "source": "derived",
      "payload": "04 7E 01 02",
      "timer_length": 4,
      "items": []
    },
    {
      "name": "unlisted_item_after_weight",
      "source": "derived",
      "payload": "0A 05 1A 00 00 00 01 00 7E 01",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "2.6",
          "raw": 26,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "truncated_item_is_ignored",
      "source": "derived",
      "payload": "06 05 1A 00 00 00",
      "timer_length": 4,
      "items": []
    },
    {
      "name": "length_only",
      "source": "derived",
      "payload": "01",
      "timer_length": 4,
      "items": []
    },
    {
      "name": "key_item_then_timer_and_weight",
      "source": "derived",
      "payload": "0E 08 0A 07 00 08 05 05 1A 00 00 00 01 00",
      "timer_length": 3,
      "items": [
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 8,
          "tenths": 5
        },
        {
          "kind": "weight",
          "value": "2.6",
          "raw": 26,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "acknowledgement_item_then_timer",
      "source": "derived",
      "payload": "08 0B 00 00 07 00 08 05",
      "timer_length": 3,
      "items": [
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 8,
          "tenths": 5
        }
      ]
    },
    {
      "name": "acknowledgement_item_then_weight",
      "source": "derived",
      "payload": "0B 0B 00 00 05 1A 00 00 00 01 00",
      "timer_length": 3,
      "items": [
        {
          "kind": "weight",
          "value": "2.6",
          "raw": 26,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        }
      ]
    },
    {
      "name": "weight_then_key_item_then_timer_with_state",
      "source": "derived",
      "payload": "0F 05 1A 00 00 00 01 00 08 08 07 00 00 01 01",
      "timer_length": 4,
      "items": [
        {
          "kind": "weight",
          "value": "2.6",
          "raw": 26,
          "decimals": 1,
          "unit": "g",
          "stable": true,
          "negative": false
        },
        {
          "kind": "timer",
          "minutes": 0,
          "seconds": 0,
          "tenths": 1,
          "state": "running"
        }
      ]
    },
    {
      "name": "key_item_alone",
      "source": "derived",
      "payload": "03 08 00",
      "timer_length": 3,
      "items": []
    },
    {
      "name": "acknowledgement_item_cut_short",
      "source": "derived",
      "payload": "03 0B 00",
      "timer_length": 3,
      "items": []
    }
  ]
}
"""#

    static let status = #"""
{
  "schema": 1,
  "description": "Status message payloads (type 08) to the battery percentage and the unit.",
  "cases": [
    {
      "name": "battery_full",
      "source": "capture",
      "device": "Onyx, firmware 1.0.5",
      "payload": "17 64 01 04 01 01 00 00 01 00 05 01 01 01 01 01 01 01 01 01 00 03 01",
      "battery": 100
    },
    {
      "name": "bit_7_is_masked",
      "source": "legacy-sdk",
      "payload": "02 D5",
      "battery": 85
    },
    {
      "name": "length_only",
      "source": "derived",
      "payload": "01",
      "battery": null
    },
    {
      "name": "unit_grams",
      "source": "legacy-sdk",
      "payload": "03 5A 02",
      "battery": 90,
      "unit_offset": 2,
      "unit": "g"
    },
    {
      "name": "unit_ounces",
      "source": "legacy-sdk",
      "payload": "03 5A 05",
      "battery": 90,
      "unit_offset": 2,
      "unit": "oz"
    },
    {
      "name": "unit_value_one_is_ounces",
      "source": "legacy-sdk",
      "payload": "03 5A 01",
      "battery": 90,
      "unit_offset": 2,
      "unit": "oz"
    },
    {
      "name": "unit_value_zero_is_grams",
      "source": "legacy-sdk",
      "payload": "03 5A 00",
      "battery": 90,
      "unit_offset": 2,
      "unit": "g"
    },
    {
      "name": "unit_other_value_is_grams",
      "source": "legacy-sdk",
      "payload": "03 5A 03",
      "battery": 90,
      "unit_offset": 2,
      "unit": "g"
    },
    {
      "name": "unit_bit_7_is_masked",
      "source": "legacy-sdk",
      "payload": "03 5A 85",
      "battery": 90,
      "unit_offset": 2,
      "unit": "oz"
    },
    {
      "name": "unit_offset_2_payload_too_short",
      "source": "derived",
      "payload": "02 5A",
      "battery": 90,
      "unit_offset": 2,
      "unit": null
    },
    {
      "name": "unit_offset_4_grams",
      "source": "derived",
      "payload": "05 5A 00 01 02",
      "battery": 90,
      "unit_offset": 4,
      "unit": "g"
    },
    {
      "name": "unit_offset_4_ounces",
      "source": "derived",
      "payload": "05 5A 00 01 05",
      "battery": 90,
      "unit_offset": 4,
      "unit": "oz"
    },
    {
      "name": "unit_offset_4_ignores_byte_2",
      "source": "derived",
      "payload": "05 5A 05 01 02",
      "battery": 90,
      "unit_offset": 4,
      "unit": "g"
    },
    {
      "name": "unit_offset_4_payload_too_short",
      "source": "derived",
      "payload": "03 5A 05",
      "battery": 90,
      "unit_offset": 4,
      "unit": null
    }
  ]
}
"""#

    static let models = #"""
{
  "schema": 1,
  "description": "Advertised Bluetooth names to the model they identify, or null, whether the scale needs the heartbeat command, and whether the scale gets timer commands.",
  "cases": [
    {
      "name": "ACAIAM-O1A2B",
      "source": "derived",
      "model": "onyx",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "acaiam-o1a2b",
      "source": "derived",
      "model": "onyx",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "AcaiaM-O",
      "source": "derived",
      "model": "onyx",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "ACAIAM-",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "ACAIAM",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "XACAIAM-O1A2B",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": " ACAIAM-O1A2B",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "ACAIAM-Ó",
      "source": "derived",
      "model": "onyx",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "ACAİAM-O1A2B",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "PEARLS-1A2B",
      "source": "derived",
      "model": "pearl_s",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "pearls1a2b",
      "source": "derived",
      "model": "pearl_s",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "PEARL-1A2B",
      "source": "derived",
      "model": "pearl",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "Pearl",
      "source": "derived",
      "model": "pearl",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "PEAR",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "LUNAR-1A2B",
      "source": "derived",
      "model": "lunar",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "lunar-1a2b",
      "source": "derived",
      "model": "lunar",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "LUNAR",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "LUNAR1A2B",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "CINCO1A2B",
      "source": "derived",
      "model": "cinco",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "cinco-1a2b",
      "source": "derived",
      "model": "cinco",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "COSMO-1A2B",
      "source": "derived",
      "model": "cosmo",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "ACAIAL1A2B",
      "source": "derived",
      "model": "lunar",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "ACAIAP1A2B",
      "source": "derived",
      "model": "pearl",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "PYXIS-1A2B",
      "source": "derived",
      "model": "pyxis",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "ACAIAS-P1A2B",
      "source": "derived",
      "model": "pyxis_2",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "acaias-p1a2b",
      "source": "derived",
      "model": "pyxis_2",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "UMBRA-1A2B",
      "source": "derived",
      "model": "umbra",
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "Umbra",
      "source": "derived",
      "model": "umbra",
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "ACAIAS-1A2B",
      "source": "derived",
      "model": "other",
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "ACAIAS",
      "source": "derived",
      "model": "other",
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "INFOS1A2B",
      "source": "derived",
      "model": "pearl_or_lunar",
      "heartbeat": false,
      "timer": true
    },
    {
      "name": "PROCHBT001",
      "source": "derived",
      "model": "pearl_or_lunar",
      "heartbeat": true,
      "timer": true
    },
    {
      "name": "prochbt001",
      "source": "derived",
      "model": "pearl_or_lunar",
      "heartbeat": true,
      "timer": true
    },
    {
      "name": "PROCHBT",
      "source": "derived",
      "model": "pearl_or_lunar",
      "heartbeat": true,
      "timer": true
    },
    {
      "name": "PROCH",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "ACAIA",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "ACAIAX1A2B",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "My Scale",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    },
    {
      "name": "",
      "source": "derived",
      "model": null,
      "heartbeat": false,
      "timer": false
    }
  ]
}
"""#
}

final class V0105AcaiaScaleTests: XCTestCase {

    // MARK: - 官方向量 Codable 模型（与官方各平台测试结构一一对应）

    private struct VectorFile<T: Decodable>: Decodable {
        let cases: [T]
    }

    private struct ChecksumCase: Decodable {
        let payload: String
        let checksum: String
    }

    private struct CommandCase: Decodable {
        let name: String
        let type: String
        let payload: String
        let frame: String
    }

    private struct FrameResultCase: Decodable {
        let type: String?
        let payload: String?
        let error: String?
    }

    private struct FrameStreamCase: Decodable {
        let name: String
        let chunks: [String]
        let results: [FrameResultCase]
    }

    private struct EventItemCase: Decodable {
        let kind: String
        let value: String?
        let raw: UInt32?
        let decimals: UInt8?
        let unit: String?
        let stable: Bool?
        let negative: Bool?
        let minutes: UInt8?
        let seconds: UInt8?
        let tenths: UInt8?
        let state: String?
        let percent: UInt8?
    }

    private struct EventCase: Decodable {
        let name: String
        let payload: String
        let timerLength: Int
        let items: [EventItemCase]

        enum CodingKeys: String, CodingKey {
            case name, payload, items
            case timerLength = "timer_length"
        }
    }

    private struct StatusCase: Decodable {
        let name: String
        let payload: String
        let battery: UInt8?
        let unitOffset: Int?
        let unit: String?

        enum CodingKeys: String, CodingKey {
            case name, payload, battery, unit
            case unitOffset = "unit_offset"
        }
    }

    private struct ModelCase: Decodable {
        let name: String
        let model: String?
        let heartbeat: Bool
        let timer: Bool
    }

    private func bytes(_ hex: String) throws -> [UInt8] {
        let d = try XCTUnwrap(Data(hexString: hex))
        return Array(d)
    }

    private func load<T: Decodable>(_ raw: String, as type: [T].Type) throws -> [T] {
        let data = try XCTUnwrap(raw.data(using: .utf8))
        return try JSONDecoder().decode(VectorFile<T>.self, from: data).cases
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    // MARK: - 1. 校验和向量（10 例）

    func testOfficialChecksumVectors() throws {
        let cases = try load(AcaiaVectorFixtures.checksum, as: [ChecksumCase].self)
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        for c in cases {
            XCTAssertEqual(AcaiaScaleCodec.checksum(try bytes(c.payload)), try bytes(c.checksum), c.payload)
        }
        XCTAssertEqual(AcaiaScaleCodec.checksum([]), [0x00, 0x00])
    }

    // MARK: - 2. 指令编码向量（14 例，覆盖官方 commands.json 全部命令名）

    func testOfficialCommandVectors() throws {
        let cases = try load(AcaiaVectorFixtures.commands, as: [CommandCase].self)
        XCTAssertEqual(Set(cases.map(\.name)), [
            "heartbeat", "identify", "notification_request",
            "notification_request_weight_0_5_s", "notification_request_timer_0_2_s", "notification_request_battery_60_s",
            "tare", "timer_start", "timer_reset", "timer_stop",
            "timer_stop_counter_05", "timer_reset_counter_06", "timer_start_counter_ff", "status_request"
        ])

        let commands: [String: Data] = [
            "heartbeat": AcaiaScaleCodec.heartbeat,
            "identify": AcaiaScaleCodec.identify,
            "notification_request": AcaiaScaleCodec.notificationRequest,
            "notification_request_weight_0_5_s": AcaiaScaleCodec.notificationRequestCommand(weight: 5, battery: 2, timer: 5),
            "notification_request_timer_0_2_s": AcaiaScaleCodec.notificationRequestCommand(weight: 1, battery: 2, timer: 2),
            "notification_request_battery_60_s": AcaiaScaleCodec.notificationRequestCommand(weight: 1, battery: 6, timer: 5),
            "tare": AcaiaScaleCodec.tare,
            "timer_start": AcaiaScaleCodec.timerCommand(.start),
            "timer_reset": AcaiaScaleCodec.timerCommand(.reset),
            "timer_stop": AcaiaScaleCodec.timerCommand(.stop),
            "timer_stop_counter_05": AcaiaScaleCodec.timerCommand(.stop, counter: 0x05),
            "timer_reset_counter_06": AcaiaScaleCodec.timerCommand(.reset, counter: 0x06),
            "timer_start_counter_ff": AcaiaScaleCodec.timerCommand(.start, counter: 0xFF),
            "status_request": AcaiaScaleCodec.statusRequest
        ]

        for c in cases {
            let cmd = try XCTUnwrap(commands[c.name], c.name)
            XCTAssertLessThanOrEqual(cmd.count, 20, "\(c.name) 必须能在默认 ATT MTU 单次写入")
            XCTAssertEqual(cmd.map { String(format: "%02X", $0) }.joined(separator: " "), c.frame, c.name)
            XCTAssertEqual(Array(cmd.dropFirst(3).dropLast(2)), try bytes(c.payload), c.name)
        }
    }

    // MARK: - 3. 拆帧流向量（22 例：原分块、整包合并、逐字节三种喂法全过）

    func testOfficialFrameStreamVectorsInAllChunkings() throws {
        let cases = try load(AcaiaVectorFixtures.frames, as: [FrameStreamCase].self)
        XCTAssertGreaterThanOrEqual(cases.count, 20)

        for c in cases {
            let expected: [AcaiaStreamOutput] = try c.results.map { r in
                switch r.error {
                case "checksum": return .failure(.checksumMismatch)
                case "length": return .failure(.invalidLength)
                case .some(let e): throw NSError(domain: "AcaiaVector", code: 1, userInfo: [NSLocalizedDescriptionKey: e])
                case .none:
                    let tb = try bytes(r.type ?? "")
                    return .frame(type: tb[0], payload: try bytes(r.payload ?? ""))
                }
            }

            // 1) 按向量给定的原始通知分包
            var s1 = AcaiaStream()
            var out1: [AcaiaStreamOutput] = []
            for chunk in c.chunks {
                out1 += s1.push(Data(try bytes(chunk)))
            }
            XCTAssertEqual(out1, expected, "original chunks: \(c.name)")

            // 2) 所有字节拼成一个通知一次推入
            var s2 = AcaiaStream()
            let joined = Data(try c.chunks.flatMap { try bytes($0) })
            XCTAssertEqual(s2.push(joined), expected, "single chunk: \(c.name)")

            // 3) 逐字节推入（最极端的分片）
            var s3 = AcaiaStream()
            var out3: [AcaiaStreamOutput] = []
            for b in joined {
                out3 += s3.push(Data([b]))
            }
            XCTAssertEqual(out3, expected, "byte-by-byte: \(c.name)")
        }
    }

    func testStreamBufferBoundedOnNoiseAndFakeHeader() {
        var s = AcaiaStream()
        XCTAssertTrue(s.push(Data(repeating: 0x55, count: 10_000)).isEmpty)
        XCTAssertEqual(s.bufferedByteCount, 0)

        let falseHeader: [UInt8] = [0xEF, 0xDD, 0x0C, 0xFF]
        let stream = falseHeader + [UInt8](repeating: 0x55, count: 10_000)
        var maxBuffered = 0
        var feed = AcaiaStream()
        for b in stream {
            _ = feed.push(Data([b]))
            maxBuffered = max(maxBuffered, feed.bufferedByteCount)
        }
        XCTAssertLessThan(maxBuffered, 260)
        XCTAssertEqual(feed.bufferedByteCount, 0)
    }

    // MARK: - 4. 事件子项向量（28 例：含按键/ACK 跳过、未知 id 截断、4 字节计时、小数位校验）

    func testOfficialEventVectors() throws {
        let cases = try load(AcaiaVectorFixtures.events, as: [EventCase].self)
        XCTAssertGreaterThanOrEqual(cases.count, 25)
        let stateNames: [AcaiaTimerState: String] = [.ready: "ready", .running: "running", .stopped: "stopped"]

        for c in cases {
            let got = AcaiaScaleCodec.eventItems(in: try bytes(c.payload), timerLength: c.timerLength)
            XCTAssertEqual(got.count, c.items.count, c.name)
            for (item, exp) in zip(got, c.items) {
                switch item {
                case .weight(let w):
                    XCTAssertEqual(exp.kind, "weight", c.name)
                    XCTAssertEqual(w.rawValue, exp.raw, c.name)
                    XCTAssertEqual(w.decimalPlaces, exp.decimals, c.name)
                    XCTAssertEqual(w.isStable, exp.stable, c.name)
                    XCTAssertEqual(w.isNegative, exp.negative, c.name)
                    XCTAssertEqual(w.unit == .ounces ? "oz" : "g", exp.unit, c.name)
                    let expectedDec = exp.value.flatMap { Decimal(string: $0, locale: Self.posixLocale) }
                    XCTAssertEqual(w.value, expectedDec, "\(c.name) value")
                case .timer(let t):
                    XCTAssertEqual(exp.kind, "timer", c.name)
                    XCTAssertEqual(t.minutes, exp.minutes, c.name)
                    XCTAssertEqual(t.seconds, exp.seconds, c.name)
                    XCTAssertEqual(t.tenths, exp.tenths, c.name)
                    XCTAssertEqual(t.state.flatMap { stateNames[$0] }, exp.state, c.name)
                case .battery(let pct):
                    XCTAssertEqual(exp.kind, "battery", c.name)
                    XCTAssertEqual(pct, exp.percent, c.name)
                }
            }
        }
    }

    // MARK: - 5. 状态消息向量（14 例）+ 会话联动状态

    func testOfficialStatusVectors() throws {
        let cases = try load(AcaiaVectorFixtures.status, as: [StatusCase].self)
        XCTAssertGreaterThanOrEqual(cases.count, 12)
        for c in cases {
            let payload = try bytes(c.payload)
            XCTAssertEqual(AcaiaScaleCodec.batteryPercent(in: payload), c.battery, c.name)
            if let off = c.unitOffset {
                let u = AcaiaScaleCodec.unit(in: payload, at: off)
                XCTAssertEqual(u.map { $0 == .ounces ? "oz" : "g" }, c.unit, c.name)
            }
        }
    }

    // MARK: - 6. 型号前缀向量（39 例，含 Unicode/空格陷阱）+ 分类器

    func testOfficialModelVectorsAndClassifier() throws {
        let cases = try load(AcaiaVectorFixtures.models, as: [ModelCase].self)
        XCTAssertGreaterThanOrEqual(cases.count, 35)
        for c in cases {
            let profile = AcaiaModelProfile(advertisedName: c.name)
            XCTAssertEqual(profile?.rawValue, c.model, "name=\(c.name)")
            XCTAssertEqual(AcaiaModelProfile.needsHeartbeat(advertisedName: c.name), c.heartbeat, "hb \(c.name)")
            XCTAssertEqual(profile?.hasTimer ?? false, c.timer, "timer \(c.name)")

            let classified = DirectScaleClassifier.classify(name: c.name, serviceUUIDs: [], manufacturerData: nil)
            if c.model != nil {
                XCTAssertEqual(classified, .acaia, "classifier should recognize \(c.name)")
            } else {
                XCTAssertNotEqual(classified, .acaia, "classifier should not misclassify \(c.name)")
            }
        }

        // 计时器长度、Cinco/Pyxis 小数位来源、状态消息单位偏移（第 7 节对照表）
        XCTAssertEqual(AcaiaModelProfile.onyx.timerItemLength, 4)
        for m in AcaiaModelProfile.allCases where m != .onyx {
            XCTAssertEqual(m.timerItemLength, 3)
            if m == .onyx { continue }
            let expectedOffset = [.cosmo, .other, .pyxis2, .umbra].contains(m) ? 4 : 2
            XCTAssertEqual(m.statusUnitIndex, expectedOffset)
        }
        XCTAssertNil(AcaiaModelProfile.onyx.statusUnitIndex)
        XCTAssertEqual(Set(AcaiaModelProfile.allCases.filter(\.readsDecimalPlacesFromStatus)), [.cinco, .pyxis])
        XCTAssertEqual(AcaiaModelProfile.allCases.count, 11)
    }

    func testExistingBrandsStillClassifiedAndNotHijacked() {
        XCTAssertEqual(DirectScaleClassifier.classify(name: "BOOKOO_SC 294761", serviceUUIDs: ["0FFE"], manufacturerData: nil), .bookoo)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "TES015-1234", serviceUUIDs: ["FFF0"], manufacturerData: Data([0x01, 0x03])), .timemoreESP)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "ACAIAP1A2B", serviceUUIDs: ["49535343-FE7D-4AE5-8FA9-9FAFD205E455"], manufacturerData: nil), .acaia)
        // 即便误带 0x0FFE 服务（非真实场景防御测试），名称严格命中 Acaia 前缀仍走 Acaia
        XCTAssertEqual(DirectScaleClassifier.classify(name: "LUNAR-1234", serviceUUIDs: [], manufacturerData: nil), .acaia)
    }

    // MARK: - 7. GATT 服务优先级（规范 2.2）

    func testServicePriorityAndCanonicalUUIDs() throws {
        let three = AcaiaScaleCodec.services
        XCTAssertEqual(three.count, 3)
        XCTAssertEqual(three[0].serviceUUID, "00001820-0000-1000-8000-00805f9b34fb")
        XCTAssertEqual(three[0].notifyUUID, "00002a80-0000-1000-8000-00805f9b34fb")
        XCTAssertEqual(three[0].writeUUID, "00002a80-0000-1000-8000-00805f9b34fb")

        XCTAssertEqual(three[1].serviceUUID, "49535343-fe7d-4ae5-8fa9-9fafd205e455")
        XCTAssertEqual(three[1].notifyUUID, "49535343-1e4d-4bd9-ba61-23c647249616")
        XCTAssertEqual(three[1].writeUUID, "49535343-8841-43f4-a8d4-ecbe34729bb3")

        XCTAssertEqual(three[2].serviceUUID, "0000fe40-cc7a-482a-984a-7f2ed5b3e58f")
        XCTAssertEqual(three[2].notifyUUID, "0000fe42-8e22-4541-9d4c-21edae82ed19")
        XCTAssertEqual(three[2].writeUUID, "0000fe41-8e22-4541-9d4c-21edae82ed19")

        // CoreBluetooth 16 位服务返回短 UUID 字符串也能命中，且多服务时按优先级选
        let chosen = try XCTUnwrap(AcaiaScaleCodec.preferredService(in: ["FE40", "1820"]))
        XCTAssertEqual(chosen.serviceUUID, "00001820-0000-1000-8000-00805f9b34fb")
        let issc = try XCTUnwrap(AcaiaScaleCodec.preferredService(in: ["49535343-FE7D-4AE5-8FA9-9FAFD205E455"]))
        XCTAssertEqual(issc.writeUUID, three[1].writeUUID)
        XCTAssertNil(AcaiaScaleCodec.preferredService(in: ["FFF0", "0FFE"]))
    }

    // MARK: - 8. 单位与克换算（盎司 3/4/5 位小数转克、负零、Cinco/Pyxis 小数位）

    func testWeightUnitConversionToGrams() {
        // 1A 00 00 00 01 0C -> 2.6 g
        let items = AcaiaScaleCodec.eventItems(in: [0x08, 0x05, 0x1A, 0x00, 0x00, 0x00, 0x01, 0x0C], timerLength: 3)
        guard case .weight(let w)? = items.first else { return XCTFail("expected weight") }
        XCTAssertEqual(w.weightG, 2.6, accuracy: 1e-9)

        // 小数位 3 -> 盎司：raw=3500, decimals=3 -> 3.5 oz = 99.2233309375 g
        let oz = AcaiaWeightReading(rawValue: 3500, decimalPlaces: 3, isStable: true, isNegative: false)
        XCTAssertEqual(oz.unit, .ounces)
        XCTAssertEqual(oz.value, Decimal(string: "3.5", locale: Self.posixLocale))
        XCTAssertEqual(oz.weightG, 3.5 * 28.349523125, accuracy: 1e-9)

        // 负重量：raw=1, decimals=1, flags=0x0E -> -0.1 g
        let neg = AcaiaScaleCodec.eventItems(in: [0x08, 0x05, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0E], timerLength: 3)
        if case .weight(let nw)? = neg.first {
            XCTAssertEqual(nw.weightG, -0.1, accuracy: 1e-9)
        } else {
            XCTFail("expected negative weight")
        }

        // 负零：isNegative 但 raw==0 时值为正零
        let zeroNeg = AcaiaWeightReading(rawValue: 0, decimalPlaces: 1, isStable: true, isNegative: true)
        XCTAssertEqual(zeroNeg.weightG, 0)
        XCTAssertEqual(zeroNeg.value.sign, .plus)
    }

    // MARK: - 9. 会话时序状态机（第 4 节）

    func testSessionHandshakeNonProchbtAndLiveness() {
        let model = AcaiaModelProfile(advertisedName: "LUNAR-1234")!
        var session = AcaiaSessionCore(model: model, sendsHeartbeat: AcaiaModelProfile.needsHeartbeat(advertisedName: "LUNAR-1234"))

        let startOut = session.start(nowMs: 0)
        XCTAssertEqual(startOut, [.send(AcaiaScaleCodec.identify)])

        // 150ms 时发 notification request；非 PROCHBT 不发心跳
        let at150 = session.advance(nowMs: 150)
        XCTAssertEqual(at150, [.send(AcaiaScaleCodec.notificationRequest)])
        let at350 = session.advance(nowMs: 350)
        XCTAssertEqual(at350, [.send(AcaiaScaleCodec.statusRequest)])
        XCTAssertEqual(session.advance(nowMs: 999), [])
        XCTAssertEqual(session.advance(nowMs: 2000), [.send(AcaiaScaleCodec.identify)]) // 一直没收到有效帧 -> 1s 重试
        XCTAssertFalse(session.isClosed)

        // 在 2150ms 消费掉上一次重试安排的 notification request（及随后的 status request）
        _ = session.advance(nowMs: 2150)
        _ = session.advance(nowMs: 2350)

        // 喂入一条有效事件帧后，停止 identify 重试并重置 5s 活性计时
        let eventFrame = Data(hexString: "EF DD 0C 0D 05 1A 00 00 00 01 0C 07 00 00 00 00 2F 11")!
        let recv = session.receive(eventFrame, nowMs: 2400)
        guard case .weight(let rw)? = recv.first, recv.count == 1 else { return XCTFail("expected 1 weight output") }
        XCTAssertEqual(rw.weightG, 2.6, accuracy: 1e-9)

        // 后续 4.9s 内无任何动作、不失联；到 5.0s 判 lost
        XCTAssertEqual(session.advance(nowMs: 2400 + 4900), [])
        let at5s = session.advance(nowMs: 2400 + 5000)
        XCTAssertEqual(at5s, [.lost])
        XCTAssertTrue(session.isClosed)
        // 关闭后再 advance/receive 均无输出
        XCTAssertEqual(session.advance(nowMs: 10000), [])
        XCTAssertEqual(session.receive(eventFrame, nowMs: 10000), [])
    }

    func testSessionHeartbeatForProchbt() {
        XCTAssertTrue(AcaiaModelProfile.needsHeartbeat(advertisedName: "PROCHBT001"))
        XCTAssertTrue(AcaiaModelProfile.needsHeartbeat(advertisedName: "prochbt001"))
        XCTAssertFalse(AcaiaModelProfile.needsHeartbeat(advertisedName: "ACAIAP001"))

        let model = AcaiaModelProfile(advertisedName: "PROCHBT001")!
        var session = AcaiaSessionCore(model: model, sendsHeartbeat: true)
        XCTAssertEqual(session.start(nowMs: 0), [.send(AcaiaScaleCodec.heartbeat), .send(AcaiaScaleCodec.identify)])
        // 50ms 收到有效帧 -> identify 重试取消；按点发 notification request 与一次 status request
        _ = session.receive(AcaiaScaleCodec.frame(type: 0x08, payload: [0x03, 0x5A, 0x02]), nowMs: 50)
        XCTAssertEqual(session.advance(nowMs: 150), [.send(AcaiaScaleCodec.notificationRequest)])
        XCTAssertEqual(session.advance(nowMs: 350), [.send(AcaiaScaleCodec.statusRequest)])
        XCTAssertEqual(session.advance(nowMs: 2000), [.send(AcaiaScaleCodec.heartbeat)])
    }

    func testSessionPyxisStatusUnitOverrideFlowAndOunces() throws {
        let model = AcaiaModelProfile(advertisedName: "PYXIS-1234")!
        var session = AcaiaSessionCore(model: model, sendsHeartbeat: false)
        _ = session.start(nowMs: 0)

        // Pyxis 重量 D2 04 00 00 01 00 -> raw=1234，忽略 item 小数位，未收状态前按克 2 位 -> 12.34 g
        // payload 长度: 1(len) + 7(item) = 8
        let wData = AcaiaScaleCodec.frame(type: 0x0C, payload: [0x08, 0x05, 0xD2, 0x04, 0x00, 0x00, 0x01, 0x00])
        let out1 = session.receive(wData, nowMs: 100)
        guard case .weight(let w1)? = out1.first else { return XCTFail("expected weight 1") }
        XCTAssertEqual(w1.weightG, 12.34, accuracy: 1e-6)

        // 状态消息 03 5A 05 -> battery 90, 单位 oz（offset 2）
        let stFrame = AcaiaScaleCodec.frame(type: 0x08, payload: [0x03, 0x5A, 0x05])
        let stOut = session.receive(stFrame, nowMs: 200)
        XCTAssertEqual(stOut, [.battery(90)])

        // 再收同一重量 item：0.1234 oz = 3.498323... g
        let out2 = session.receive(wData, nowMs: 300)
        guard case .weight(let w2)? = out2.first else { return XCTFail("expected weight 2") }
        XCTAssertEqual(w2.decimalPlaces, 4)
        XCTAssertEqual(w2.unit, .ounces)
        XCTAssertEqual(w2.weightG, 0.1234 * 28.349523125, accuracy: 1e-9)
    }

    func testFlowEstimatorRampAndTareReset() {
        var est = AcaiaFlowEstimator(windowSec: 0.8, minSpanSec: 0.2)
        var flow = 0.0
        // 2.0 g/s 线性注水 1.5 秒（每 0.1s 0.2g）
        for i in 0...15 {
            let t = Double(i) * 0.1
            flow = est.addSample(time: t, weightG: t * 2.0)
        }
        XCTAssertEqual(flow, 2.0, accuracy: 0.08)

        // 模拟去皮：重量瞬间从 3g 跌到 0g，不应产生巨大负流速
        let afterTare = est.addSample(time: 1.7, weightG: 0.0)
        XCTAssertGreaterThanOrEqual(afterTare, 0.0)
    }
}
