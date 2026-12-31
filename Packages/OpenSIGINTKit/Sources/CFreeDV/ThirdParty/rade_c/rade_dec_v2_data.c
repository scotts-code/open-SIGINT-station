/* Changed for open-SIGINT-station by Tools/vendor_freedv.py: the weights are in a file */
/* Auto generated from checkpoint checkpoint_epoch_200.pth */
/* Copyright (C) 2025 David Rowe. Generated from a model trained with radae
   (https://github.com/drowe67/radae), which is under the same licence.
   SPDX-License-Identifier: BSD-2-Clause -- see LICENSE, and "Model weights"
   and "Licence" in README.md */

#include "config.h"
/* Keep the float weights: Opus's config.h sets DISABLE_DEBUG_FLOAT, which would
   leave only the int8 copies of the quantised layers. */
#undef DISABLE_DEBUG_FLOAT

#include "rade_dec_v2_data.h"

#ifndef DUMP_BINARY_WEIGHTS
int init_radedecv2(RADEDecV2 *model, const WeightArray *arrays) {
    if (linear_init(&model->dec_v2_dense1, arrays, "dec_v2_dense1_bias", NULL, NULL,"dec_v2_dense1_weights_float", NULL, NULL, NULL, 56, 128)) return 1;
    if (linear_init(&model->dec_v2_glu1, arrays, "dec_v2_glu1_bias", "dec_v2_glu1_subias", "dec_v2_glu1_weights_int8","dec_v2_glu1_weights_float", NULL, NULL, "dec_v2_glu1_scale", 128, 128)) return 1;
    if (linear_init(&model->dec_v2_glu2, arrays, "dec_v2_glu2_bias", "dec_v2_glu2_subias", "dec_v2_glu2_weights_int8","dec_v2_glu2_weights_float", NULL, NULL, "dec_v2_glu2_scale", 128, 128)) return 1;
    if (linear_init(&model->dec_v2_glu3, arrays, "dec_v2_glu3_bias", "dec_v2_glu3_subias", "dec_v2_glu3_weights_int8","dec_v2_glu3_weights_float", NULL, NULL, "dec_v2_glu3_scale", 128, 128)) return 1;
    if (linear_init(&model->dec_v2_glu4, arrays, "dec_v2_glu4_bias", "dec_v2_glu4_subias", "dec_v2_glu4_weights_int8","dec_v2_glu4_weights_float", NULL, NULL, "dec_v2_glu4_scale", 128, 128)) return 1;
    if (linear_init(&model->dec_v2_glu5, arrays, "dec_v2_glu5_bias", "dec_v2_glu5_subias", "dec_v2_glu5_weights_int8","dec_v2_glu5_weights_float", NULL, NULL, "dec_v2_glu5_scale", 128, 128)) return 1;
    if (linear_init(&model->dec_v2_output, arrays, "dec_v2_output_bias", NULL, NULL,"dec_v2_output_weights_float", NULL, NULL, NULL, 928, 84)) return 1;
    if (linear_init(&model->dec_v2_gru1_input, arrays, "dec_v2_gru1_input_bias", "dec_v2_gru1_input_subias", "dec_v2_gru1_input_weights_int8","dec_v2_gru1_input_weights_float", "dec_v2_gru1_input_weights_idx", NULL, "dec_v2_gru1_input_scale", 128, 384)) return 1;
    if (linear_init(&model->dec_v2_gru1_recurrent, arrays, "dec_v2_gru1_recurrent_bias", "dec_v2_gru1_recurrent_subias", "dec_v2_gru1_recurrent_weights_int8","dec_v2_gru1_recurrent_weights_float", NULL, NULL, "dec_v2_gru1_recurrent_scale", 128, 384)) return 1;
    if (linear_init(&model->dec_v2_gru2_input, arrays, "dec_v2_gru2_input_bias", "dec_v2_gru2_input_subias", "dec_v2_gru2_input_weights_int8","dec_v2_gru2_input_weights_float", "dec_v2_gru2_input_weights_idx", NULL, "dec_v2_gru2_input_scale", 288, 384)) return 1;
    if (linear_init(&model->dec_v2_gru2_recurrent, arrays, "dec_v2_gru2_recurrent_bias", "dec_v2_gru2_recurrent_subias", "dec_v2_gru2_recurrent_weights_int8","dec_v2_gru2_recurrent_weights_float", NULL, NULL, "dec_v2_gru2_recurrent_scale", 128, 384)) return 1;
    if (linear_init(&model->dec_v2_gru3_input, arrays, "dec_v2_gru3_input_bias", "dec_v2_gru3_input_subias", "dec_v2_gru3_input_weights_int8","dec_v2_gru3_input_weights_float", "dec_v2_gru3_input_weights_idx", NULL, "dec_v2_gru3_input_scale", 448, 384)) return 1;
    if (linear_init(&model->dec_v2_gru3_recurrent, arrays, "dec_v2_gru3_recurrent_bias", "dec_v2_gru3_recurrent_subias", "dec_v2_gru3_recurrent_weights_int8","dec_v2_gru3_recurrent_weights_float", NULL, NULL, "dec_v2_gru3_recurrent_scale", 128, 384)) return 1;
    if (linear_init(&model->dec_v2_gru4_input, arrays, "dec_v2_gru4_input_bias", "dec_v2_gru4_input_subias", "dec_v2_gru4_input_weights_int8","dec_v2_gru4_input_weights_float", "dec_v2_gru4_input_weights_idx", NULL, "dec_v2_gru4_input_scale", 608, 384)) return 1;
    if (linear_init(&model->dec_v2_gru4_recurrent, arrays, "dec_v2_gru4_recurrent_bias", "dec_v2_gru4_recurrent_subias", "dec_v2_gru4_recurrent_weights_int8","dec_v2_gru4_recurrent_weights_float", NULL, NULL, "dec_v2_gru4_recurrent_scale", 128, 384)) return 1;
    if (linear_init(&model->dec_v2_gru5_input, arrays, "dec_v2_gru5_input_bias", "dec_v2_gru5_input_subias", "dec_v2_gru5_input_weights_int8","dec_v2_gru5_input_weights_float", "dec_v2_gru5_input_weights_idx", NULL, "dec_v2_gru5_input_scale", 768, 384)) return 1;
    if (linear_init(&model->dec_v2_gru5_recurrent, arrays, "dec_v2_gru5_recurrent_bias", "dec_v2_gru5_recurrent_subias", "dec_v2_gru5_recurrent_weights_int8","dec_v2_gru5_recurrent_weights_float", NULL, NULL, "dec_v2_gru5_recurrent_scale", 128, 384)) return 1;
    if (linear_init(&model->dec_v2_conv1, arrays, "dec_v2_conv1_bias", "dec_v2_conv1_subias", "dec_v2_conv1_weights_int8","dec_v2_conv1_weights_float", NULL, NULL, "dec_v2_conv1_scale", 512, 32)) return 1;
    if (linear_init(&model->dec_v2_conv2, arrays, "dec_v2_conv2_bias", "dec_v2_conv2_subias", "dec_v2_conv2_weights_int8","dec_v2_conv2_weights_float", NULL, NULL, "dec_v2_conv2_scale", 832, 32)) return 1;
    if (linear_init(&model->dec_v2_conv3, arrays, "dec_v2_conv3_bias", "dec_v2_conv3_subias", "dec_v2_conv3_weights_int8","dec_v2_conv3_weights_float", NULL, NULL, "dec_v2_conv3_scale", 1152, 32)) return 1;
    if (linear_init(&model->dec_v2_conv4, arrays, "dec_v2_conv4_bias", "dec_v2_conv4_subias", "dec_v2_conv4_weights_int8","dec_v2_conv4_weights_float", NULL, NULL, "dec_v2_conv4_scale", 1472, 32)) return 1;
    if (linear_init(&model->dec_v2_conv5, arrays, "dec_v2_conv5_bias", "dec_v2_conv5_subias", "dec_v2_conv5_weights_int8","dec_v2_conv5_weights_float", NULL, NULL, "dec_v2_conv5_scale", 1792, 32)) return 1;
    return 0;
}
#endif /* DUMP_BINARY_WEIGHTS */
