// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// The models rade_rx.c and rade_rx_v2.c read, in place of arrays compiled in. Set on
// the calling thread for the length of a receiver's setup (oss_freedv.c).

#ifndef OSS_FREEDV_WEIGHTS_H
#define OSS_FREEDV_WEIGHTS_H

#include "nnet.h"

const WeightArray *oss_freedv_v1_weights(void);
const WeightArray *oss_freedv_v2_weights(void);
const WeightArray *oss_freedv_sync_weights(void);

#endif
