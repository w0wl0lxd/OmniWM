// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

#include "OmniWMAudioTap.h"

#include <math.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

struct omni_audio_gain {
    _Atomic float gain;
    UInt32 source_channels;
};

static float sanitize_sample(float value) {
    return isfinite(value) ? value : 0.0f;
}

omni_audio_gain *omni_audio_gain_create(UInt32 source_channels, float gain) {
    if (source_channels == 0 || (size_t)source_channels > UINT32_MAX / sizeof(float)) {
        return NULL;
    }
    omni_audio_gain *state = malloc(sizeof *state);
    if (state == NULL) {
        return NULL;
    }
    atomic_init(&state->gain, sanitize_sample(gain));
    state->source_channels = source_channels;
    return state;
}

void omni_audio_gain_destroy(omni_audio_gain *state) {
    free(state);
}

void omni_audio_gain_set(omni_audio_gain *state, float gain) {
    if (state == NULL) {
        return;
    }
    atomic_store_explicit(&state->gain, sanitize_sample(gain), memory_order_relaxed);
}

static const AudioBuffer *source_buffer(const AudioBufferList *input, UInt32 channels) {
    if (input == NULL || channels == 0) {
        return NULL;
    }
    for (UInt32 index = input->mNumberBuffers; index > 0; index--) {
        const AudioBuffer *buffer = &input->mBuffers[index - 1];
        if (buffer->mNumberChannels == channels && buffer->mData != NULL) {
            return buffer;
        }
    }
    return NULL;
}

static float source_sample(const float *samples, UInt32 channels, UInt32 frame, uint64_t output_channel,
                           uint64_t output_channels) {
    const float *row = samples + (size_t)frame * channels;
    if (output_channels == 1 && channels > 1) {
        float sum = 0.0f;
        for (UInt32 channel = 0; channel < channels; channel++) {
            sum += sanitize_sample(row[channel]);
        }
        return sanitize_sample(sum / (float)channels);
    }
    if (channels == 1) {
        return output_channel < 2 ? sanitize_sample(row[0]) : 0.0f;
    }
    return output_channel < (uint64_t)channels ? sanitize_sample(row[(UInt32)output_channel]) : 0.0f;
}

OSStatus omni_audio_gain_render(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                const AudioTimeStamp *input_time, AudioBufferList *output,
                                const AudioTimeStamp *output_time, void *client) {
    (void)device;
    (void)now;
    (void)input_time;
    (void)output_time;
    if (output == NULL) {
        return noErr;
    }
    const omni_audio_gain *state = client;
    uint64_t output_channels = 0;
    for (UInt32 index = 0; index < output->mNumberBuffers; index++) {
        output_channels += output->mBuffers[index].mNumberChannels;
    }
    const AudioBuffer *source = state != NULL ? source_buffer(input, state->source_channels) : NULL;
    float raw_gain = state != NULL ? atomic_load_explicit(&state->gain, memory_order_relaxed) : 0.0f;
    float gain = sanitize_sample(raw_gain);
    uint64_t first_channel = 0;
    for (UInt32 index = 0; index < output->mNumberBuffers; index++) {
        AudioBuffer *buffer = &output->mBuffers[index];
        UInt32 channels = buffer->mNumberChannels;
        if (buffer->mData == NULL || channels == 0) {
            if (buffer->mData != NULL && buffer->mDataByteSize > 0) {
                memset(buffer->mData, 0, buffer->mDataByteSize);
            }
            first_channel += channels;
            continue;
        }
        memset(buffer->mData, 0, buffer->mDataByteSize);
        if (source != NULL && source->mNumberChannels > 0 && gain != 0.0f) {
            size_t frame_bytes = sizeof(float) * (size_t)channels;
            size_t source_frame_bytes = sizeof(float) * (size_t)source->mNumberChannels;
            UInt32 frames = (UInt32)((size_t)buffer->mDataByteSize / frame_bytes);
            UInt32 source_frames = (UInt32)((size_t)source->mDataByteSize / source_frame_bytes);
            UInt32 count = frames < source_frames ? frames : source_frames;
            float *samples = buffer->mData;
            for (UInt32 frame = 0; frame < count; frame++) {
                for (UInt32 channel = 0; channel < channels; channel++) {
                    float scaled = gain * source_sample(source->mData, source->mNumberChannels, frame,
                                                        first_channel + (uint64_t)channel, output_channels);
                    samples[(size_t)frame * channels + channel] = sanitize_sample(scaled);
                }
            }
        }
        first_channel += channels;
    }
    return noErr;
}

struct omni_audio_ring {
    _Atomic UInt64 claimed;
    _Atomic UInt64 committed;
    UInt32 source_channels;
    UInt32 mask;
    _Atomic float samples[];
};

omni_audio_ring *omni_audio_ring_create(UInt32 source_channels, UInt32 capacity) {
    if (source_channels == 0 || (size_t)source_channels > UINT32_MAX / sizeof(float) || capacity == 0 ||
        (capacity & (capacity - 1)) != 0 ||
        (size_t)capacity > (SIZE_MAX - sizeof(omni_audio_ring)) / sizeof(_Atomic float)) {
        return NULL;
    }
    omni_audio_ring *ring = malloc(sizeof *ring + sizeof(_Atomic float) * (size_t)capacity);
    if (ring == NULL) {
        return NULL;
    }
    atomic_init(&ring->claimed, 0);
    atomic_init(&ring->committed, 0);
    ring->source_channels = source_channels;
    ring->mask = capacity - 1;
    for (UInt32 index = 0; index < capacity; index++) {
        atomic_init(&ring->samples[index], 0);
    }
    return ring;
}

void omni_audio_ring_destroy(omni_audio_ring *ring) {
    free(ring);
}

void omni_audio_ring_write(omni_audio_ring *ring, const float *samples, UInt32 frames) {
    if (ring == NULL || samples == NULL || frames == 0) {
        return;
    }
    UInt64 position = atomic_load_explicit(&ring->committed, memory_order_relaxed);
    atomic_store_explicit(&ring->claimed, position + frames, memory_order_relaxed);
    atomic_thread_fence(memory_order_seq_cst);
    UInt32 channels = ring->source_channels;
    for (UInt32 frame = 0; frame < frames; frame++) {
        const float *row = samples + (size_t)frame * channels;
        float sum = 0.0f;
        for (UInt32 channel = 0; channel < channels; channel++) {
            sum += sanitize_sample(row[channel]);
        }
        float mixed = sanitize_sample(sum / (float)channels);
        atomic_store_explicit(&ring->samples[(position + frame) & ring->mask], mixed, memory_order_relaxed);
    }
    atomic_store_explicit(&ring->committed, position + frames, memory_order_release);
}

UInt64 omni_audio_ring_position(const omni_audio_ring *ring) {
    if (ring == NULL) {
        return 0;
    }
    return atomic_load_explicit(&ring->committed, memory_order_acquire);
}

bool omni_audio_ring_read(const omni_audio_ring *ring, UInt64 start, float *samples, UInt32 count) {
    if (ring == NULL || (count > 0 && samples == NULL)) {
        return false;
    }
    UInt64 capacity = (UInt64)ring->mask + 1;
    UInt64 committed = atomic_load_explicit(&ring->committed, memory_order_acquire);
    if (count > capacity || start > committed || count > committed - start || committed - start > capacity) {
        return false;
    }
    for (UInt32 index = 0; index < count; index++) {
        samples[index] = atomic_load_explicit(&ring->samples[(start + index) & ring->mask], memory_order_relaxed);
    }
    atomic_thread_fence(memory_order_seq_cst);
    UInt64 claimed = atomic_load_explicit(&ring->claimed, memory_order_relaxed);
    return claimed >= start && claimed - start <= capacity;
}

OSStatus omni_audio_ring_capture(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                 const AudioTimeStamp *input_time, AudioBufferList *output,
                                 const AudioTimeStamp *output_time, void *client) {
    (void)device;
    (void)now;
    (void)input_time;
    (void)output_time;
    omni_audio_ring *ring = client;
    const AudioBuffer *source = ring != NULL ? source_buffer(input, ring->source_channels) : NULL;
    if (source != NULL && source->mNumberChannels > 0) {
        UInt32 frames = (UInt32)((size_t)source->mDataByteSize / (sizeof(float) * (size_t)source->mNumberChannels));
        omni_audio_ring_write(ring, source->mData, frames);
    }
    if (output != NULL) {
        for (UInt32 index = 0; index < output->mNumberBuffers; index++) {
            AudioBuffer *buffer = &output->mBuffers[index];
            if (buffer->mData != NULL) {
                memset(buffer->mData, 0, buffer->mDataByteSize);
            }
        }
    }
    return noErr;
}
