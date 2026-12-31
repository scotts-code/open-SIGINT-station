/* Changed for open-SIGINT-station by Tools/vendor_freedv.py: the weights are in a file */
/* Auto generated from checkpoint checkpoint_epoch_200.pth */
/* Copyright (C) 2026 David Rowe. Generated from a model trained with radae
   (https://github.com/drowe67/radae), which is under the same licence.
   SPDX-License-Identifier: BSD-2-Clause -- see LICENSE, and "Model weights"
   and "Licence" in README.md */

#include "config.h"
/* Keep the float weights: Opus's config.h sets DISABLE_DEBUG_FLOAT, which would
   leave only the int8 copies of the quantised layers. */
#undef DISABLE_DEBUG_FLOAT

#include "rade_sync_data.h"

#ifndef DUMP_BINARY_WEIGHTS
int init_radesync(RADESync *model, const WeightArray *arrays) {
    if (linear_init(&model->sync_dense1, arrays, "sync_dense1_bias", NULL, NULL,"sync_dense1_weights_float", NULL, NULL, NULL, 56, 64)) return 1;
    if (linear_init(&model->sync_dense2, arrays, "sync_dense2_bias", NULL, NULL,"sync_dense2_weights_float", NULL, NULL, NULL, 64, 64)) return 1;
    if (linear_init(&model->sync_dense3, arrays, "sync_dense3_bias", NULL, NULL,"sync_dense3_weights_float", NULL, NULL, NULL, 64, 1)) return 1;
    return 0;
}
#endif /* DUMP_BINARY_WEIGHTS */
