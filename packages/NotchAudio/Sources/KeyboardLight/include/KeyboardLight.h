//
//  KeyboardLight.h
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#pragma once

/// The reported level of a single backlit keyboard, or -1 if unavailable.
float RebrabKeyboardLight(void);

#ifdef __OBJC__
@class NSObject;
/// Reads only a client implementing the checked interface. No framework lookup.
float RebrabKeyboardLightFromClient(NSObject * _Nonnull client);
#endif
