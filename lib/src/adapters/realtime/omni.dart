import 'dart:convert';

import '../../realtime/audio.dart';
import '../../realtime/route.dart';
import 'adapter.dart';

/// Qwen Omni and GLM share the older event names, with different audio
/// settings and model selection. All mutable state belongs to one socket.
class OmniAdapter extends RealtimeAdapter {
  OmniAdapter(super.route, super.upstream, super.downstream);

  bool get _glm => route.provider == RealtimeProvider.glm;
  bool _configured = false;
  bool _implicitUpdate = false;
  String _voice = 'tongtong';
  PcmDownsampler _resampler = PcmDownsampler();

  static const _types = {
    'response.audio.delta': 'response.output_audio.delta',
    'response.audio.done': 'response.output_audio.done',
    'response.audio_transcript.delta': 'response.output_audio_transcript.delta',
    'response.audio_transcript.done': 'response.output_audio_transcript.done',
    'response.text.delta': 'response.output_text.delta',
    'response.text.done': 'response.output_text.done',
    'conversation.item.created': 'conversation.item.added',
  };

  @override
  bool prepareInput(Event event) {
    if (_configured || event['type'] == 'session.update') return true;
    // GA clients can send audio without a session.update. Negotiate the
    // correct model and sample rate before releasing any buffered input.
    final config = _configure({});
    _configured = _implicitUpdate = true;
    upstream({'type': 'session.update', 'session': config});
    return false;
  }

  @override
  void fromClient(Event event) {
    final type = event['type'];
    if (type == 'session.update') {
      if (event['session'] is! Event) {
        throw const FormatException('session.update requires a session.');
      }
      final config = _configure(object(event['session']));
      _configured = true;
      upstream({...event, 'session': config});
      return;
    }

    if (type == 'input_audio_buffer.append' && route.inputRate == 16000) {
      final bytes = _resampler.convert(decodePcm(event['audio']));
      if (bytes.isEmpty) return;
      event = {...event, 'audio': base64Encode(bytes)};
    } else if (type == 'input_audio_buffer.clear' ||
        type == 'input_audio_buffer.commit') {
      _resampler = PcmDownsampler();
    } else if (type == 'response.create' && event['response'] != null) {
      final response = object(event['response']);
      final audio = object(response.remove('audio'));
      checkPcm(audio);
      final output = object(audio['output']);
      if (output.containsKey('voice')) {
        response['voice'] = providerVoice(output['voice']);
      }
      _modalities(response);
      if (response.containsKey('max_output_tokens')) {
        response['max_output_tokens'] = _limit(response['max_output_tokens']);
      }
      event = {...event, 'response': response};
    } else if (type == 'conversation.item.create' && event['item'] is Event) {
      event = {...event, 'item': _item(object(event['item']), toGA: false)};
    }
    upstream(event);
  }

  dynamic _limit(dynamic value) =>
      _glm && (value == 'inf' || (value is int && value > 1024)) ? 1024 : value;

  void _modalities(Event config) {
    final modes = config.remove('output_modalities');
    if (modes == null) return;
    if (modes is! List) {
      throw const FormatException('Invalid output_modalities.');
    }
    config['modalities'] = modes.contains('audio') ? ['text', 'audio'] : modes;
  }

  Event _configure(Event config) {
    final kind = config.remove('type');
    if (kind != null && kind != 'realtime') {
      throw const FormatException('Only realtime conversations are supported.');
    }
    config.remove('model');
    _modalities(config);
    if (config.containsKey('max_output_tokens')) {
      config['max_response_output_tokens'] = _limit(
        config.remove('max_output_tokens'),
      );
    }
    final audio = object(config.remove('audio'));
    checkPcm(audio);
    final input = object(audio['input']);
    final output = object(audio['output']);
    if (output.containsKey('voice')) {
      config['voice'] = providerVoice(output.remove('voice'));
    }
    if (input.containsKey('turn_detection')) {
      config['turn_detection'] = input.remove('turn_detection');
    } else if (!_configured) {
      config.putIfAbsent('turn_detection', () => {'type': 'server_vad'});
    }

    if (_glm) {
      if (config['voice'] is String) _voice = config['voice'];
      config['model'] = route.upstreamModel;
      config['voice'] = _voice;
      config['input_audio_format'] = route.inputRate == 16000
          ? 'pcm16'
          : 'pcm24';
      config['output_audio_format'] = 'pcm';
      config['beta_fields'] = {
        'chat_mode': 'audio',
        ...object(config['beta_fields']),
      };
      if (config['turn_detection'] == null) config.remove('turn_detection');
      if (input.containsKey('noise_reduction')) {
        config['input_audio_noise_reduction'] = input['noise_reduction'];
      }
    } else {
      if (input.containsKey('transcription')) {
        config['input_audio_transcription'] =
            input.remove('transcription') == null
            ? null
            : {'model': 'qwen3-asr-flash-realtime'};
      }
      input.remove('noise_reduction');
      if (!_configured || input.containsKey('format')) {
        input['format'] = {'type': 'pcm', 'sample_rate': route.inputRate};
      }
      if (!_configured || output.containsKey('format')) {
        output['format'] = {'type': 'pcm', 'sample_rate': 24000};
      }
      if (input.isNotEmpty || output.isNotEmpty) {
        config['audio'] = {
          if (input.isNotEmpty) 'input': input,
          if (output.isNotEmpty) 'output': output,
        };
      }
    }
    return config;
  }

  @override
  void fromServer(Event event) {
    final type = event['type'];
    if (type == 'error') {
      if (_implicitUpdate) _configured = false;
      _implicitUpdate = false;
      sendError(event);
      return;
    }
    if (type == 'session.updated' && _implicitUpdate) {
      _implicitUpdate = false;
      return;
    }
    final result = {...event, 'type': _types[type] ?? type};
    if (event['session'] is Event) {
      result['session'] = _session(object(event['session']));
    }
    if (event['response'] is Event) {
      final response = object(event['response']);
      _outputModes(response);
      if (response['output'] case final List items) {
        response['output'] = [for (final item in items) _item(object(item))];
      }
      result['response'] = response;
    }
    if (event['item'] is Event) result['item'] = _item(object(event['item']));
    if (event['part'] is Event) {
      result['part'] = _part(object(event['part']), true);
    }
    downstream(result);
    if (type == 'conversation.item.created' &&
        result['item']?['status'] != 'in_progress') {
      downstream({
        ...result,
        'type': 'conversation.item.done',
        'event_id': '${event['event_id'] ?? 'item'}_done',
      });
    }
  }

  void _outputModes(Event config) {
    final modes = config.remove('modalities');
    if (modes is List) {
      config['output_modalities'] = modes.contains('audio')
          ? ['audio']
          : ['text'];
    }
  }

  Event _session(Event config) {
    _outputModes(config);
    config['type'] = 'realtime';
    config['model'] = route.model;
    if (config.containsKey('max_response_output_tokens')) {
      config['max_output_tokens'] = config.remove('max_response_output_tokens');
    }
    config.remove('input_audio_format');
    config.remove('output_audio_format');
    final audio = object(config['audio']);
    final input = object(audio['input']);
    final output = object(audio['output']);
    for (final pair in const {
      'turn_detection': 'turn_detection',
      'input_audio_noise_reduction': 'noise_reduction',
      'input_audio_transcription': 'transcription',
    }.entries) {
      if (config.containsKey(pair.key)) {
        input[pair.value] = config.remove(pair.key);
      }
    }
    final voice = config.remove('voice');
    if (voice != null) output['voice'] ??= voice;
    config['audio'] = {
      'input': {...input, 'format': pcm},
      'output': {...output, 'format': pcm},
    };
    return config;
  }

  Event _item(Event item, {bool toGA = true}) {
    if (item['content'] case final List content) {
      item['content'] = [for (final part in content) _part(object(part), toGA)];
    }
    return item;
  }

  Event _part(Event part, bool toGA) {
    part['type'] = switch ((part['type'], toGA)) {
      ('text', true) => 'output_text',
      ('audio', true) => 'output_audio',
      ('output_text', false) => 'text',
      ('output_audio', false) => 'audio',
      _ => part['type'],
    };
    return part;
  }
}
