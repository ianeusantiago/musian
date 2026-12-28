// Raw dart:ffi bindings for engine/include/musian/musian_engine.h.
import 'dart:ffi';
import 'dart:io' show Platform;

String musianLibraryName({required bool isWindows}) {
  if (isWindows) return 'musian_engine.dll';
  throw UnsupportedError('Musian engine is not available on this platform');
}

final class MusianEngine extends Opaque {}

typedef EnginePtr = Pointer<MusianEngine>;

/// `MusianNoteEx` (musian_engine.h): 48 bytes, version [kMusianNoteExVersion].
const kMusianNoteExVersion = 1;

final class MusianNoteEx extends Struct {
  @Uint32()
  external int size;
  @Uint32()
  external int version;
  @Int32()
  external int startTicks;
  @Int32()
  external int lengthTicks;
  @Float()
  external double velocity;
  @Float()
  external double pan;
  @Float()
  external double release;
  @Float()
  external double modX;
  @Float()
  external double modY;
  @Float()
  external double finePitch;
  @Uint8()
  external int pitch;
  @Uint8()
  external int muted;
  @Uint8()
  external int slide;
  @Uint8()
  external int porta;
  @Uint8()
  external int color;
  @Array(3)
  external Array<Uint8> reserved;
}

/// MusianOutputCaps.
final class MusianOutputCaps extends Struct {
  @Int32()
  external int minFrames;
  @Int32()
  external int maxFrames;
  @Int32()
  external int stepFrames;
  @Int32()
  external int defaultFrames;
  @Int32()
  external int rates;
}

/// MusianOutputInfo.
final class MusianOutputInfo extends Struct {
  @Int32()
  external int state;
  @Int32()
  external int reason;
  @Int32()
  external int mode;
  @Int32()
  external int bufferFrames;
  @Int32()
  external int latencyFrames;
  @Int32()
  external int sampleRate;
}

/// `MusianTempoPoint` (musian_engine.h): curve 0 linear, 1 step.
final class MusianTempoPoint extends Struct {
  @Double()
  external double tick;
  @Double()
  external double bpm;
  @Int32()
  external int curve;
}

/// `MusianMidiEvent` (musian_engine.h): 72 bytes.
final class MusianMidiEvent extends Struct {
  @Int64()
  external int frame;
  @Double()
  external double tick;
  @Int64()
  external int clock;
  @Int32()
  external int type;
  @Int32()
  external int device;
  @Int32()
  external int midiChannel;
  @Int32()
  external int data;
  @Float()
  external double value;
  @Int32()
  external int channel;
  @Int32()
  external int state;
  @Int32()
  external int pass;
  @Int32()
  external int pattern;
  @Int32()
  external int forced;
  @Int32()
  external int note;
  @Int32()
  external int reserved;
}

/// `MusianTimeSig` (musian_engine.h).
final class MusianTimeSig extends Struct {
  @Int64()
  external int tick;
  @Int32()
  external int num;
  @Int32()
  external int den;
}

/// `MusianLoudness` (musian_engine.h).
final class MusianLoudness extends Struct {
  @Float()
  external double momentary;
  @Float()
  external double shortTerm;
  @Float()
  external double integrated;
  @Float()
  external double truePeak;
  @Float()
  external double peakL;
  @Float()
  external double peakR;
  @Float()
  external double rmsL;
  @Float()
  external double rmsR;
}

/// `MusianCpuLoad` (musian_engine.h).
final class MusianCpuLoad extends Struct {
  @Float()
  external double average;
  @Float()
  external double peak;
  @Int64()
  external int lateBlocks;
}

/// `MusianLoadItem` (musian_engine.h): kind 0 channel, 1 insert, 2 effect.
final class MusianLoadItem extends Struct {
  @Int32()
  external int kind;
  @Int32()
  external int id;
  @Int32()
  external int slot;
  @Float()
  external double load;
}

/// `MusianStepEx` (musian_engine.h): 40 bytes, version [kMusianStepExVersion].
const kMusianStepExVersion = 1;

final class MusianStepEx extends Struct {
  @Uint32()
  external int size;
  @Uint32()
  external int version;
  @Float()
  external double velocity;
  @Float()
  external double release;
  @Float()
  external double finePitch;
  @Float()
  external double modX;
  @Float()
  external double modY;
  @Float()
  external double pan;
  @Float()
  external double shift;
  @Uint8()
  external int pitch;
  @Uint8()
  external int rep;
  @Uint8()
  external int on;
  @Uint8()
  external int reserved;
}

class MusianBindings {
  MusianBindings(DynamicLibrary lib)
      : create = lib.lookupFunction<EnginePtr Function(Int32), EnginePtr Function(int)>(
            'musian_create'),
        destroy = lib.lookupFunction<Void Function(EnginePtr), void Function(EnginePtr)>(
            'musian_destroy'),
        startDevice = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_start_device'),
        stopDevice = lib.lookupFunction<Void Function(EnginePtr), void Function(EnginePtr)>(
            'musian_stop_device'),
        deviceHealthy = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_device_healthy'),
        addTrack = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_add_track'),
        loadClip = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Pointer<Char>, Int64),
            int Function(EnginePtr, int, Pointer<Char>, int)>('musian_load_clip'),
        moveClip = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int64),
            int Function(EnginePtr, int, int, int)>('musian_move_clip'),
        removeClip = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_remove_clip'),
        clipLength = lib.lookupFunction<Int64 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_clip_length'),
        clipPeaks = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Pointer<Float>, Int32),
            int Function(EnginePtr, int, Pointer<Float>, int)>('musian_clip_peaks'),
        setTrackVolume = lib.lookupFunction<Void Function(EnginePtr, Int32, Float),
            void Function(EnginePtr, int, double)>('musian_set_track_volume'),
        setTrackPan = lib.lookupFunction<Void Function(EnginePtr, Int32, Float),
            void Function(EnginePtr, int, double)>('musian_set_track_pan'),
        setTrackMute = lib.lookupFunction<Void Function(EnginePtr, Int32, Int32),
            void Function(EnginePtr, int, int)>('musian_set_track_mute'),
        setTrackSolo = lib.lookupFunction<Void Function(EnginePtr, Int32, Int32),
            void Function(EnginePtr, int, int)>('musian_set_track_solo'),
        play = lib.lookupFunction<Void Function(EnginePtr), void Function(EnginePtr)>(
            'musian_play'),
        stop = lib.lookupFunction<Void Function(EnginePtr), void Function(EnginePtr)>(
            'musian_stop'),
        pause = lib.lookupFunction<Void Function(EnginePtr), void Function(EnginePtr)>(
            'musian_pause'),
        setBpm = lib.lookupFunction<Int32 Function(EnginePtr, Double),
            int Function(EnginePtr, double)>('musian_set_bpm'),
        setLoop = lib.lookupFunction<Int32 Function(EnginePtr, Int64, Int64, Int32),
            int Function(EnginePtr, int, int, int)>('musian_set_loop'),
        setTempoMap = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<MusianTempoPoint>, Int32),
            int Function(EnginePtr, Pointer<MusianTempoPoint>, int)>('musian_set_tempo_map'),
        setTimeSignatures = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<MusianTimeSig>, Int32),
            int Function(EnginePtr, Pointer<MusianTimeSig>, int)>('musian_set_time_signatures'),
        setLoopRegion = lib.lookupFunction<Int32 Function(EnginePtr, Int64, Int64),
            int Function(EnginePtr, int, int)>('musian_set_loop_region'),
        placeClipTicks = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Double, Double),
            int Function(EnginePtr, int, int, double, double)>('musian_place_clip_ticks'),
        tickToFrame = lib.lookupFunction<Int64 Function(EnginePtr, Double),
            int Function(EnginePtr, double)>('musian_tick_to_frame'),
        frameToTick = lib.lookupFunction<Double Function(EnginePtr, Int64),
            double Function(EnginePtr, int)>('musian_frame_to_tick'),
        setMetronome = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_set_metronome'),
        setMasterVolume = lib.lookupFunction<Void Function(EnginePtr, Float),
            void Function(EnginePtr, double)>('musian_set_master_volume'),
        setClipRegion = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int64, Int64),
            int Function(EnginePtr, int, int, int)>('musian_set_clip_region'),
        setClipGain = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Float),
            int Function(EnginePtr, int, double)>('musian_set_clip_gain'),
        setClipMute = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_set_clip_mute'),
        duplicateClip = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int64),
            int Function(EnginePtr, int, int, int)>('musian_duplicate_clip'),
        seek = lib.lookupFunction<Int32 Function(EnginePtr, Int64),
            int Function(EnginePtr, int)>('musian_seek'),
        position = lib.lookupFunction<Int64 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_position'),
        masterPeak = lib.lookupFunction<
            Void Function(EnginePtr, Pointer<Float>, Pointer<Float>),
            void Function(EnginePtr, Pointer<Float>, Pointer<Float>)>('musian_master_peak'),
        addChannel = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>),
            int Function(EnginePtr, Pointer<Char>)>('musian_add_channel'),
        removeChannel = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_remove_channel'),
        setChannelVolume = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Float),
            int Function(EnginePtr, int, double)>('musian_set_channel_volume'),
        setChannelPan = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Float),
            int Function(EnginePtr, int, double)>('musian_set_channel_pan'),
        setChannelMute = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_set_channel_mute'),
        setChannelSolo = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_set_channel_solo'),
        setStep = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_set_step'),
        setPatternLength = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_set_pattern_length'),
        setSwing = lib.lookupFunction<Int32 Function(EnginePtr, Float),
            int Function(EnginePtr, double)>('musian_set_swing'),
        setSongMode = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_set_song_mode'),
        previewChannel = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_preview_channel'),
        setChannelNotesEx = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Pointer<MusianNoteEx>, Int32),
            int Function(EnginePtr, int, Pointer<MusianNoteEx>, int)>('musian_set_channel_notes_ex'),
        previewNote = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_preview_note'),
        liveNoteOn = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_live_note_on'),
        liveNoteOff = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_live_note_off'),
        livePanic = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>('musian_live_panic'),
        midiInRescan = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_midi_in_rescan'),
        midiInListed = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_midi_in_listed'),
        recordSetAudio = lib.lookupFunction<Int32 Function(EnginePtr, Int32), int Function(EnginePtr, int)>(
            'musian_record_set_audio'),
        midiInInfo = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Pointer<Char>, Int32, Pointer<Char>, Int32, Pointer<Int32>),
            int Function(EnginePtr, int, Pointer<Char>, int, Pointer<Char>, int,
                Pointer<Int32>)>('musian_midi_in_info'),
        midiInOpen = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>),
            int Function(EnginePtr, Pointer<Char>)>('musian_midi_in_open'),
        midiInClose = lib.lookupFunction<Int32 Function(EnginePtr, Int32), int Function(EnginePtr, int)>(
            'musian_midi_in_close'),
        midiInState = lib.lookupFunction<Int32 Function(EnginePtr, Int32), int Function(EnginePtr, int)>(
            'musian_midi_in_state'),
        midiInConfig = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_midi_in_config'),
        midiSetTarget = lib.lookupFunction<Int32 Function(EnginePtr, Int32), int Function(EnginePtr, int)>(
            'musian_midi_set_target'),
        midiPoll = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<MusianMidiEvent>, Int32),
            int Function(EnginePtr, Pointer<MusianMidiEvent>, int)>('musian_midi_poll'),
        midiDropped = lib.lookupFunction<Int64 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_midi_dropped'),
        recordSetNotes = lib.lookupFunction<Int32 Function(EnginePtr, Int32), int Function(EnginePtr, int)>(
            'musian_record_set_notes'),
        setStretchEnabled = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_set_stretch_enabled'),
        setOriginalBpm = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Double),
            int Function(EnginePtr, int, int, double)>('musian_set_original_bpm'),
        clipRegion = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Pointer<Int64>, Pointer<Int64>, Pointer<Int64>),
            int Function(EnginePtr, int, Pointer<Int64>, Pointer<Int64>, Pointer<Int64>)>('musian_clip_region'),
        stretchGeneration = lib.lookupFunction<Int64 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_stretch_generation'),
        setInsertVolume = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Float),
            int Function(EnginePtr, int, double)>('musian_set_insert_volume'),
        setInsertPan = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Float),
            int Function(EnginePtr, int, double)>('musian_set_insert_pan'),
        setInsertMute = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_set_insert_mute'),
        setInsertSolo = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_set_insert_solo'),
        setInsertStereoSep = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Float),
            int Function(EnginePtr, int, double)>('musian_set_insert_stereo_sep'),
        setInsertPhaseInvert = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_set_insert_phase_invert'),
        setInsertSwap = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_set_insert_swap'),
        routeChannel = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_route_channel'),
        routeTrack = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_route_track'),
        setInsertEq = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float, Float),
            int Function(EnginePtr, int, int, double, double)>('musian_set_insert_eq'),
        setInsertEqQ = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_set_eq_q'),
        setInsertDelay = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Float),
            int Function(EnginePtr, int, double)>('musian_set_insert_delay'),
        setSendPre = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_set_send_pre'),
        insertCount = lib.lookupFunction<Int32 Function(), int Function()>('musian_insert_count'),
        mixerPeaks = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Float>),
            int Function(EnginePtr, Pointer<Float>)>('musian_mixer_peaks'),
        scopeWatch = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_scope_watch'),
        scopeRead = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Int32, Pointer<Int64>, Pointer<Float>, Int32),
            int Function(EnginePtr, int, int, Pointer<Int64>, Pointer<Float>, int)>('musian_scope_read'),
        scopeSpectrum = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Pointer<Float>, Int32, Int32),
            int Function(EnginePtr, int, int, Pointer<Float>, int, int)>('musian_scope_spectrum'),
        loudness = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Pointer<MusianLoudness>),
            int Function(EnginePtr, int, int, Pointer<MusianLoudness>)>('musian_loudness'),
        loudnessReset = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_loudness_reset'),
        cpuLoad = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<MusianCpuLoad>),
            int Function(EnginePtr, Pointer<MusianCpuLoad>)>('musian_cpu_load'),
        cpuDetail = lib.lookupFunction<Int32 Function(EnginePtr, Int32), int Function(EnginePtr, int)>(
            'musian_cpu_detail'),
        cpuItems = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<MusianLoadItem>, Int32),
            int Function(EnginePtr, Pointer<MusianLoadItem>, int)>('musian_cpu_items'),
        mixerSend = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float, Int32),
            int Function(EnginePtr, int, int, double, int)>('musian_mixer_send'),
        mixerToMaster = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_mixer_to_master'),
        addSynthChannel = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_add_synth_channel'),
        addInstrument = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_add_instrument_channel'),
        instrumentParam = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_instrument_param'),
        instrumentGet = lib.lookupFunction<Float Function(EnginePtr, Int32, Int32),
            double Function(EnginePtr, int, int)>('musian_instrument_get'),
        instrumentParamCount = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
            'musian_instrument_param_count'),
        instrumentParamDefault = lib.lookupFunction<Float Function(Int32, Int32),
            double Function(int, int)>('musian_instrument_param_default'),
        padSetLayer = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Int32, Int32, Pointer<Char>, Float, Float),
            int Function(EnginePtr, int, int, int, Pointer<Char>, double, double)>('musian_pad_set_layer'),
        padClearLayer = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_pad_clear_layer'),
        padSetInsert = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_pad_set_insert'),
        previewPad = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_preview_pad'),
        synthParam = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_synth_param'),
        samplerParam = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_channel_sampler_param'),
        samplerGet = lib.lookupFunction<Float Function(EnginePtr, Int32, Int32),
            double Function(EnginePtr, int, int)>('musian_channel_sampler_get'),
        insParam = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32, Float),
            int Function(EnginePtr, int, int, int, double)>('musian_channel_ins_param'),
        insGet = lib.lookupFunction<Float Function(EnginePtr, Int32, Int32, Int32),
            double Function(EnginePtr, int, int, int)>('musian_channel_ins_get'),
        miscParam = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_channel_misc_param'),
        miscGet = lib.lookupFunction<Float Function(EnginePtr, Int32, Int32),
            double Function(EnginePtr, int, int)>('musian_channel_misc_get'),
        noteFxDropped = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_channel_notefx_dropped'),
        fxSet = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_fx_set'),
        fxParam = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32, Float),
            int Function(EnginePtr, int, int, int, double)>('musian_fx_param'),
        fxMix = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Float),
            int Function(EnginePtr, int, int, double)>('musian_fx_mix'),
        fxEnable = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_fx_enable'),
        fxSlotsEnable = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_fx_slots_enable'),
        fxMove = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int)>('musian_fx_move'),
        patternCreate = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_pattern_create'),
        patternDelete = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_pattern_delete'),
        patternSelect = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_pattern_select'),
        patternSetLength = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_pattern_set_length'),
        setStepIn = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int, int)>('musian_set_step_in'),
        setStepEx = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Int32, Pointer<MusianStepEx>),
            int Function(EnginePtr, int, int, Pointer<MusianStepEx>)>('musian_set_step_ex'),
        setStepExIn = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Int32, Int32, Pointer<MusianStepEx>),
            int Function(EnginePtr, int, int, int, Pointer<MusianStepEx>)>('musian_set_step_ex_in'),
        addLayerChannel = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_add_layer_channel'),
        setLayerChildren = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Pointer<Int32>, Int32),
            int Function(EnginePtr, int, Pointer<Int32>, int)>('musian_set_layer_children'),
        setChannelNotesExIn = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Int32, Pointer<MusianNoteEx>, Int32),
            int Function(EnginePtr, int, int, Pointer<MusianNoteEx>, int)>('musian_set_channel_notes_ex_in'),
        addPatternClip = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int64, Int64, Int64),
            int Function(EnginePtr, int, int, int, int, int)>('musian_add_pattern_clip'),
        automationCreate = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int32, Int32),
            int Function(EnginePtr, int, int, int, int)>('musian_automation_create'),
        automationSetPoints = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Pointer<Float>, Pointer<Float>, Pointer<Float>,
                Pointer<Int32>, Int32),
            int Function(EnginePtr, int, Pointer<Float>, Pointer<Float>, Pointer<Float>,
                Pointer<Int32>, int)>('musian_automation_set_points'),
        automationDelete = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_automation_delete'),
        addAutomationClip = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int64, Int64, Int64),
            int Function(EnginePtr, int, int, int, int, int)>('musian_add_automation_clip'),
        automationValue = lib.lookupFunction<Float Function(EnginePtr, Int32, Int32, Int32, Int32),
            double Function(EnginePtr, int, int, int, int)>('musian_automation_value'),
        exportStart = lib.lookupFunction<
            Int32 Function(EnginePtr, Pointer<Char>, Int32, Int32, Int32, Int32, Int32),
            int Function(EnginePtr, Pointer<Char>, int, int, int, int, int)>('musian_export_start'),
        exportProgress = lib.lookupFunction<Float Function(EnginePtr), double Function(EnginePtr)>(
            'musian_export_progress'),
        exportState = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_export_state'),
        exportCancel = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_export_cancel'),
        exportFiles = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>, Int32),
            int Function(EnginePtr, Pointer<Char>, int)>('musian_export_files'),
        exportSetInsertName = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Pointer<Char>),
            int Function(EnginePtr, int, Pointer<Char>)>('musian_export_set_insert_name'),
        setPanLaw = lib.lookupFunction<Int32 Function(EnginePtr, Int32), int Function(EnginePtr, int)>(
            'musian_set_pan_law'),
        outputDeviceCount = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_output_device_count'),
        outputDeviceInfo = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Pointer<Char>, Int32, Pointer<Char>, Int32, Pointer<Int32>,
                Pointer<Int32>),
            int Function(EnginePtr, int, Pointer<Char>, int, Pointer<Char>, int, Pointer<Int32>,
                Pointer<Int32>)>('musian_output_device_info'),
        outputCaps = lib.lookupFunction<
            Int32 Function(EnginePtr, Pointer<Char>, Int32, Pointer<MusianOutputCaps>),
            int Function(EnginePtr, Pointer<Char>, int, Pointer<MusianOutputCaps>)>('musian_output_caps'),
        setOutput = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>, Int32, Int32),
            int Function(EnginePtr, Pointer<Char>, int, int)>('musian_set_output'),
        outputPoll = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_output_poll'),
        outputInfo = lib.lookupFunction<
            Int32 Function(EnginePtr, Pointer<MusianOutputInfo>, Pointer<Char>, Int32, Pointer<Char>, Int32),
            int Function(EnginePtr, Pointer<MusianOutputInfo>, Pointer<Char>, int, Pointer<Char>,
                int)>('musian_output_info'),
        inputDeviceCount = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_input_device_count'),
        inputDeviceInfo = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Pointer<Char>, Int32, Pointer<Char>, Int32, Pointer<Int32>,
                Pointer<Int32>),
            int Function(EnginePtr, int, Pointer<Char>, int, Pointer<Char>, int, Pointer<Int32>,
                Pointer<Int32>)>('musian_input_device_info'),
        insertSetInput = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Pointer<Char>, Int32),
            int Function(EnginePtr, int, Pointer<Char>, int)>('musian_insert_set_input'),
        insertArm = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_insert_arm'),
        insertMonitor = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_insert_monitor'),
        recordSet = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32),
            int Function(EnginePtr, int, int)>('musian_record_set'),
        recordState = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_record_state'),
        recordTakes = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>, Int32),
            int Function(EnginePtr, Pointer<Char>, int)>('musian_record_takes'),
        recordDiscard = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_record_discard'),
        recordDropped = lib.lookupFunction<Int64 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_record_dropped'),
        setLatencyCompMs = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_set_latency_comp_ms'),
        recordCheckFolder = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_record_check_folder'),
        recordTrouble = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_record_trouble'),
        recordTroubleBefore = lib.lookupFunction<Int32 Function(EnginePtr), int Function(EnginePtr)>(
            'musian_record_trouble_before'),
        recordSetFolder = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>),
            int Function(EnginePtr, Pointer<Char>)>('musian_record_set_folder'),
        setChannelSample = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Pointer<Char>),
            int Function(EnginePtr, int, Pointer<Char>)>('musian_set_channel_sample'),
        editOpen = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>),
            int Function(EnginePtr, Pointer<Char>)>('musian_edit_open'),
        editClose = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_edit_close'),
        editLength = lib.lookupFunction<Int64 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_edit_length'),
        editInfo = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Pointer<Int32>, Pointer<Int32>),
            int Function(EnginePtr, int, Pointer<Int32>, Pointer<Int32>)>('musian_edit_info'),
        editPeaks = lib.lookupFunction<
            Int32 Function(EnginePtr, Int32, Int64, Int64, Pointer<Float>, Int32),
            int Function(EnginePtr, int, int, int, Pointer<Float>, int)>('musian_edit_peaks'),
        editApply = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int32, Int64, Int64, Float),
            int Function(EnginePtr, int, int, int, int, double)>('musian_edit_apply'),
        editUndo = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_edit_undo'),
        editRedo = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_edit_redo'),
        editCanUndo = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_edit_can_undo'),
        editCanRedo = lib.lookupFunction<Int32 Function(EnginePtr, Int32),
            int Function(EnginePtr, int)>('musian_edit_can_redo'),
        editPreview = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Int64, Int64, Int32),
            int Function(EnginePtr, int, int, int, int)>('musian_edit_preview'),
        editPreviewStop = lib.lookupFunction<Int32 Function(EnginePtr),
            int Function(EnginePtr)>('musian_edit_preview_stop'),
        editPreviewPos = lib.lookupFunction<Int64 Function(EnginePtr),
            int Function(EnginePtr)>('musian_edit_preview_pos'),
        editSave = lib.lookupFunction<Int32 Function(EnginePtr, Int32, Pointer<Char>),
            int Function(EnginePtr, int, Pointer<Char>)>('musian_edit_save'),
        previewFile = lib.lookupFunction<Int32 Function(EnginePtr, Pointer<Char>, Float),
            int Function(EnginePtr, Pointer<Char>, double)>('musian_preview_file'),
        previewFileStop = lib.lookupFunction<Int32 Function(EnginePtr),
            int Function(EnginePtr)>('musian_preview_file_stop'),
        previewFileGain = lib.lookupFunction<Int32 Function(EnginePtr, Float),
            int Function(EnginePtr, double)>('musian_preview_file_gain'),
        previewFilePos = lib.lookupFunction<Double Function(EnginePtr),
            double Function(EnginePtr)>('musian_preview_file_pos'),
        fileOverview = lib.lookupFunction<
            Int32 Function(Pointer<Char>, Pointer<Float>, Int32, Pointer<Int32>, Pointer<Int32>, Pointer<Int64>,
                Pointer<Int32>),
            int Function(Pointer<Char>, Pointer<Float>, int, Pointer<Int32>, Pointer<Int32>, Pointer<Int64>,
                Pointer<Int32>)>('musian_file_overview'),
        renderOffline = lib.lookupFunction<Void Function(EnginePtr, Pointer<Float>, Int32),
            void Function(EnginePtr, Pointer<Float>, int)>('musian_render_offline');

  static DynamicLibrary open() => DynamicLibrary.open(
      musianLibraryName(isWindows: Platform.isWindows));

  final EnginePtr Function(int) create;
  final int Function(EnginePtr) patternCreate;
  final int Function(EnginePtr, int) patternDelete;
  final int Function(EnginePtr, int) patternSelect;
  final int Function(EnginePtr, int, int) patternSetLength;
  final int Function(EnginePtr, int, int, int, int) setStepIn;
  final int Function(EnginePtr, int, int, Pointer<MusianNoteEx>, int) setChannelNotesExIn;
  final int Function(EnginePtr, int, int, Pointer<MusianStepEx>) setStepEx;
  final int Function(EnginePtr, int, int, int, Pointer<MusianStepEx>) setStepExIn;
  final int Function(EnginePtr) addLayerChannel;
  final int Function(EnginePtr, int, Pointer<Int32>, int) setLayerChildren;
  final int Function(EnginePtr, int, int, int, int, int) addPatternClip;
  final int Function(EnginePtr, int, int, int, int) automationCreate;
  final int Function(EnginePtr, int, Pointer<Float>, Pointer<Float>, Pointer<Float>, Pointer<Int32>, int)
      automationSetPoints;
  final int Function(EnginePtr, int) automationDelete;
  final int Function(EnginePtr, int, int, int, int, int) addAutomationClip;
  final double Function(EnginePtr, int, int, int, int) automationValue;
  final void Function(EnginePtr) destroy;
  final int Function(EnginePtr) startDevice;
  final void Function(EnginePtr) stopDevice;
  final int Function(EnginePtr) deviceHealthy;
  final int Function(EnginePtr) addTrack;
  final int Function(EnginePtr, int, Pointer<Char>, int) loadClip;
  final int Function(EnginePtr, int, int, int) moveClip;
  final int Function(EnginePtr, int) removeClip;
  final int Function(EnginePtr, int) clipLength;
  final int Function(EnginePtr, int, Pointer<Float>, int) clipPeaks;
  final void Function(EnginePtr, int, double) setTrackVolume;
  final void Function(EnginePtr, int, double) setTrackPan;
  final void Function(EnginePtr, int, int) setTrackMute;
  final void Function(EnginePtr, int, int) setTrackSolo;
  final void Function(EnginePtr) play;
  final void Function(EnginePtr) stop;
  final void Function(EnginePtr) pause;
  final int Function(EnginePtr, double) setBpm;
  final int Function(EnginePtr, int, int, int) setLoop;
  final int Function(EnginePtr, Pointer<MusianTempoPoint>, int) setTempoMap;
  final int Function(EnginePtr, Pointer<MusianTimeSig>, int) setTimeSignatures;
  final int Function(EnginePtr, int, int) setLoopRegion;
  final int Function(EnginePtr, int, int, double, double) placeClipTicks;
  final int Function(EnginePtr, double) tickToFrame;
  final double Function(EnginePtr, int) frameToTick;
  final int Function(EnginePtr, int) setMetronome;
  final void Function(EnginePtr, double) setMasterVolume;
  final int Function(EnginePtr, int, int, int) setClipRegion;
  final int Function(EnginePtr, int, double) setClipGain;
  final int Function(EnginePtr, int, int) setClipMute;
  final int Function(EnginePtr, int, int, int) duplicateClip;
  final int Function(EnginePtr, int) seek;
  final int Function(EnginePtr) position;
  final void Function(EnginePtr, Pointer<Float>, Pointer<Float>) masterPeak;
  final void Function(EnginePtr, Pointer<Float>, int) renderOffline;
  final int Function(EnginePtr, Pointer<Char>) addChannel;
  final int Function(EnginePtr, int) removeChannel;
  final int Function(EnginePtr, int, double) setChannelVolume;
  final int Function(EnginePtr, int, double) setChannelPan;
  final int Function(EnginePtr, int, int) setChannelMute;
  final int Function(EnginePtr, int, int) setChannelSolo;
  final int Function(EnginePtr, int, int, int) setStep;
  final int Function(EnginePtr, int) setPatternLength;
  final int Function(EnginePtr, double) setSwing;
  final int Function(EnginePtr, int) setSongMode;
  final int Function(EnginePtr, int) previewChannel;
  final int Function(EnginePtr, int, Pointer<MusianNoteEx>, int) setChannelNotesEx;
  final int Function(EnginePtr, int, int, double) previewNote;
  final int Function(EnginePtr, int) setStretchEnabled;
  final int Function(EnginePtr, int, int, double) setOriginalBpm;
  final int Function(EnginePtr, int, Pointer<Int64>, Pointer<Int64>, Pointer<Int64>) clipRegion;
  final int Function(EnginePtr) stretchGeneration;
  final int Function(EnginePtr, int, double) setInsertVolume;
  final int Function(EnginePtr, int, double) setInsertPan;
  final int Function(EnginePtr, int, int) setInsertMute;
  final int Function(EnginePtr, int, int) setInsertSolo;
  final int Function(EnginePtr, int, double) setInsertStereoSep;
  final int Function(EnginePtr, int, int) setInsertPhaseInvert;
  final int Function(EnginePtr, int, int) setInsertSwap;
  final int Function(EnginePtr, int, int) routeChannel;
  final int Function(EnginePtr, int, int) routeTrack;
  final int Function(EnginePtr, int, int, double, double) setInsertEq;
  final int Function(EnginePtr, int, int, double) setInsertEqQ;
  final int Function(EnginePtr, int, double) setInsertDelay;
  final int Function(EnginePtr, int, int, int) setSendPre;
  final int Function() insertCount;
  final int Function(EnginePtr, Pointer<Float>) mixerPeaks;
  final int Function(EnginePtr, int, int, int) scopeWatch;
  final int Function(EnginePtr, int, int, Pointer<Int64>, Pointer<Float>, int) scopeRead;
  final int Function(EnginePtr, int, int, Pointer<Float>, int, int) scopeSpectrum;
  final int Function(EnginePtr, int, int, Pointer<MusianLoudness>) loudness;
  final int Function(EnginePtr, int, int) loudnessReset;
  final int Function(EnginePtr, Pointer<MusianCpuLoad>) cpuLoad;
  final int Function(EnginePtr, int) cpuDetail;
  final int Function(EnginePtr, Pointer<MusianLoadItem>, int) cpuItems;
  final int Function(EnginePtr, int, int, double, int) mixerSend;
  final int Function(EnginePtr, int, int) mixerToMaster;
  final int Function(EnginePtr) addSynthChannel;
  final int Function(EnginePtr, int) addInstrument;
  final int Function(EnginePtr, int, int, double) instrumentParam;
  final double Function(EnginePtr, int, int) instrumentGet;
  final int Function(int) instrumentParamCount;
  final double Function(int, int) instrumentParamDefault;
  final int Function(EnginePtr, int, int, int, Pointer<Char>, double, double) padSetLayer;
  final int Function(EnginePtr, int, int, int) padClearLayer;
  final int Function(EnginePtr, int, int, int) padSetInsert;
  final int Function(EnginePtr, int, int, double) previewPad;
  final int Function(EnginePtr, int, int, double) synthParam;
  final int Function(EnginePtr, int, int, double) samplerParam;
  final double Function(EnginePtr, int, int) samplerGet;
  final int Function(EnginePtr, int, int, int, double) insParam;
  final double Function(EnginePtr, int, int, int) insGet;
  final int Function(EnginePtr, int, int, double) miscParam;
  final double Function(EnginePtr, int, int) miscGet;
  final int Function(EnginePtr, int) noteFxDropped;
  final int Function(EnginePtr, int, int, int) fxSet;
  final int Function(EnginePtr, int, int, int, double) fxParam;
  final int Function(EnginePtr, int, int, double) fxMix;
  final int Function(EnginePtr, int, int, int) fxEnable;
  final int Function(EnginePtr, int, int) fxSlotsEnable;
  final int Function(EnginePtr, int, int, int) fxMove;
  final int Function(EnginePtr, Pointer<Char>, int, int, int, int, int) exportStart;
  final double Function(EnginePtr) exportProgress;
  final int Function(EnginePtr) exportState;
  final int Function(EnginePtr) exportCancel;
  final int Function(EnginePtr, Pointer<Char>, int) exportFiles;
  final int Function(EnginePtr, int, Pointer<Char>) exportSetInsertName;
  final int Function(EnginePtr, int) setPanLaw;
  final int Function(EnginePtr) outputDeviceCount;
  final int Function(EnginePtr, int, Pointer<Char>, int, Pointer<Char>, int, Pointer<Int32>,
      Pointer<Int32>) outputDeviceInfo;
  final int Function(EnginePtr, Pointer<Char>, int, Pointer<MusianOutputCaps>) outputCaps;
  final int Function(EnginePtr, Pointer<Char>, int, int) setOutput;
  final int Function(EnginePtr) outputPoll;
  final int Function(EnginePtr, Pointer<MusianOutputInfo>, Pointer<Char>, int, Pointer<Char>, int) outputInfo;
  final int Function(EnginePtr) inputDeviceCount;
  final int Function(EnginePtr, int, Pointer<Char>, int, Pointer<Char>, int, Pointer<Int32>,
      Pointer<Int32>) inputDeviceInfo;
  final int Function(EnginePtr, int, Pointer<Char>, int) insertSetInput;
  final int Function(EnginePtr, int, int) insertArm;
  final int Function(EnginePtr, int, int) insertMonitor;
  final int Function(EnginePtr, int, int, double) liveNoteOn;
  final int Function(EnginePtr, int, int) liveNoteOff;
  final int Function(EnginePtr) livePanic;
  final int Function(EnginePtr) midiInRescan;
  final int Function(EnginePtr) midiInListed;
  final int Function(EnginePtr, int) recordSetAudio;
  final int Function(EnginePtr, int, Pointer<Char>, int, Pointer<Char>, int, Pointer<Int32>) midiInInfo;
  final int Function(EnginePtr, Pointer<Char>) midiInOpen;
  final int Function(EnginePtr, int) midiInClose;
  final int Function(EnginePtr, int) midiInState;
  final int Function(EnginePtr, int, int, double) midiInConfig;
  final int Function(EnginePtr, int) midiSetTarget;
  final int Function(EnginePtr, Pointer<MusianMidiEvent>, int) midiPoll;
  final int Function(EnginePtr) midiDropped;
  final int Function(EnginePtr, int) recordSetNotes;
  final int Function(EnginePtr, int, int) recordSet;
  final int Function(EnginePtr) recordState;
  final int Function(EnginePtr, Pointer<Char>, int) recordTakes;
  final int Function(EnginePtr) recordDropped;
  final int Function(EnginePtr) recordDiscard;
  final int Function(EnginePtr) recordCheckFolder, recordTrouble, recordTroubleBefore;
  final int Function(EnginePtr, int) setLatencyCompMs;
  final int Function(EnginePtr, Pointer<Char>) recordSetFolder;
  final int Function(EnginePtr, int, Pointer<Char>) setChannelSample;
  final int Function(EnginePtr, Pointer<Char>) editOpen;
  final int Function(EnginePtr, int) editClose;
  final int Function(EnginePtr, int) editLength;
  final int Function(EnginePtr, int, Pointer<Int32>, Pointer<Int32>) editInfo;
  final int Function(EnginePtr, int, int, int, Pointer<Float>, int) editPeaks;
  final int Function(EnginePtr, int, int, int, int, double) editApply;
  final int Function(EnginePtr, int) editUndo;
  final int Function(EnginePtr, int) editRedo;
  final int Function(EnginePtr, int) editCanUndo;
  final int Function(EnginePtr, int) editCanRedo;
  final int Function(EnginePtr, int, int, int, int) editPreview;
  final int Function(EnginePtr) editPreviewStop;
  final int Function(EnginePtr) editPreviewPos;
  final int Function(EnginePtr, int, Pointer<Char>) editSave;
  final int Function(EnginePtr, Pointer<Char>, double) previewFile;
  final int Function(EnginePtr) previewFileStop;
  final int Function(EnginePtr, double) previewFileGain;
  final double Function(EnginePtr) previewFilePos;
  final int Function(Pointer<Char>, Pointer<Float>, int, Pointer<Int32>, Pointer<Int32>, Pointer<Int64>,
      Pointer<Int32>) fileOverview;
}
