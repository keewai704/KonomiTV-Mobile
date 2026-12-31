// 本家 client/src/utils/CommentUtils.ts のフィルタ正規表現。本家と同じく Base64 で持つ。

enum CommentFilterPatterns {
    static let vulgar = """
        XChpXCl8XChVXCl8cHJwcnzvvZDvvZLvvZDvvZJ8U0VYfFPjgIdYfFPil69YfFPil4tYfFPil49YfO+8s++8pe+8uHzvvLPjgIfvvLh877yz4p\
        ev77y4fO+8s+KXi++8uHzvvLPil4/vvLh844Ki44OA44Or44OIfOOCouOCveOCs3zjgqLjg4rjgqV844Ki44OK44OrfOOCpOOCq+iHrXzjgqTj\
        gY9844Kk44Oz44OdfOOBhuOCk+OBk3zjgqbjg7PjgrN844GG44KT44GhfOOCpuODs+ODgXzjgqjjgq3jg5t844GI44Gh44GI44GhfOOBiOOBo+\
        OBoXzjgqjjg4Pjg4F844GI44Gj44KNfOOCqOODg+ODrXxe44GI44KNfOOBiOOCjeOBhHzjgqjjg6185bel5Y+jfOOCquOCq+OCunzjgYrjgZXj\
        go/jgorjgb7jgpN844GK44GX44Gj44GTfOOCquOCt+ODg+OCs3zjgqrjg4PjgrXjg7N844GK44Gj44Gx44GEfOOCquODg+ODkeOCpHzjgqrjg4\
        rjg4vjg7x844GK44Gq44G7fOOCquODiuODm3zjgYrjgbHjgYR844Kq44OR44KkfO+9te++iu++n++9snzjgYrjgb7jgZ9844Kq44Oe44K/fO+9\
        te++j+++gHzjgYrjgoHjgZN844Kq44Oh44KzfO+9te++ku+9unzjgYpwfOOBiu+9kHzjgqrjg5Xjg5HjgrN844Ks44OB44Og44OBfOOCreODoe\
        OCu+OCr3zjgq3jg7Pjgr/jg55844GP44Gx44GCfOOBj+OBseOBgXzjgq/jg6rjg4jjg6rjgrl844Kv44Oz44OLfOOBlOOBj+OBlOOBj+OBlOOB\
        j+OBlOOBj3zjgrPjg7Pjg4njg7zjg6B844GR44Gk44GC44GqfOOCseODhOOCouODinzjgrHjg4TnqbR844K244O844Oh44OzfOOCt+OCs3zjgZ\
        fjgZPjgZfjgZN844K344KzfOOBmeOBkeOBmeOBkXzjgZvjgYTjgYjjgY1844Gb44GE44KKfOOBm+ODvOOCinzjgZnjgYXjgYXjgYV844GZ44GG\
        44GG44GGfOOCu+OCr+ODreOCuXzjgrvjg4Pjgq/jgrl844K744OV44OsfOOBoeOBo+OBseOBhHzjgaHjgaPjg5HjgqR844OB44OD44OR44KkfO\
        OBoeOCk+OBk3zjgaHjgIfjgZN844Gh4pev44GTfOOBoeKXi+OBk3zjgaHil4/jgZN844OB44Oz44KzfOODgeOAh+OCs3zjg4Hil6/jgrN844OB\
        4peL44KzfOODgeKXj+OCs3zjgaHjgpPjgb1844Gh44CH44G9fOOBoeKXr+OBvXzjgaHil4vjgb1844Gh4peP44G9fOODgeODs+ODnXzjg4HjgI\
        fjg51844OB4pev44OdfOODgeKXi+ODnXzjg4Hil4/jg51844Gh44KT44Gh44KTfOODgeODs+ODgeODs3zjgaHjg7zjgpN844Gh44Cc44KTfOOD\
        geOAnOODs3zjgabjgYPjgpPjgabjgYPjgpN844OG44Kj44Oz44OG44Kj44OzfOOBpuOBg+OCk+OBvXzjg4bjgqPjg7Pjg51844OH44Kr44GEfO\
        ODh+OCq+ODgeODs3zjg4fjg6rjg5jjg6t844Ga44KL44KA44GRfOOCuuODq+ODoOOCsXzjgarjgYvjgaDjgZd844Gq44GL44CH44GXfOOBquOB\
        i+KXr+OBl3zjgarjgYvil4vjgZd844Gq44GL4peP44GXfOiEseOBknzjg4zjgYR844OM44GLfOODjOOCq3zjg4zjgY1844OM44KtfOODjOOBj3\
        zjg4zjgq9844OM44GRfOODjOOCsXzjg4zjgZN844OM44KzfOOBseOBhOOCguOBv3zjgbHjgYTjgZrjgop844OR44Oz44OG44KjfOODkeOCpOOC\
        uuODqnzjg5HjgqTjg5Hjg7N844OQ44Kk44OWfOODkeODkea0u3zjg4/jg6F844OU44K544OI44OzfOODk+ODg+ODgXzjgbXjgYbjg7t844G144\
        GG4oCmfOOBteOBhXzvvozvval844G144GP44KJ44G/fOOBteOBj+OCieOCk+OBp3zjgbrjgaPjgZ9844G644KN44G644KNfOODmuODreODmuOD\
        rXzvvo3vvp/vvpvvvo3vvp/vvpt844OV44Kn44OpfOOBu+OBhuOBkeOBhHzjgbzjgaPjgY1844Od44Or44OOfOOBvOOCjeOCk3zjg5zjg63jg7\
        N8776O776e776b776dfOOBveOCjeOCinzjg53jg63jg6p8776O776f776b776YfOOBvuODvOOCk3zjgb7jgJzjgpN844Oe44Cc44OzfOODnuOD\
        s+OBjeOBpHzjg57jg7Pjgq3jg4R844G+44KT44GTfOOBvuOAh+OBk3zjgb7il6/jgZN844G+4peL44GTfOOBvuKXj+OBk3zjg57jg7PjgrN844\
        Oe44CH44KzfOODnuKXr+OCs3zjg57il4vjgrN844Oe4peP44KzfOOBvuOCk+OBleOCk3zjgoLjgaPjgZPjgop844Oi44OD44Kz44OqfOOCguOB\
        v+OCguOBv3zjg6Ljg5/jg6Ljg59844Ok44Gj44GffOODpOOBo+OBpnzjg6Tjgol844KE44KJ44Gb44KNfOODpOOCinzjg6Tjg6p844Ok44Oq44\
        OB44OzfOODpOODquODnuODs3zjg6Tjgot844Ok44KMfOODpOOCjXzjg6njg5bjg5t844Ov44Os44OhfOaEm+a2snzlkqV85ZaYfOmZsOaguHzp\
        mbDojI586Zmw5ZSHfOa3q3zpmqDmr5t86Zmw5q+bfOeUo+OCgeOCi3zlpbPjga7lrZDjga7ml6V85rGa44Gj44GV44KTfOiyneWQiHzlp6Z86L\
        Kr6YCafOmojuS5l+S9jXzlt6jkubN85beo5qC5fOW3qOWwu3zlt6jjg4Hjg7N85beo54+NfOmHkeeOiXzmnIjntYx85b6M6IOM5L2NfOWtkOeo\
        rnzlrZDkvZzjgop85bCE57K+fOa9ruWQuXzkv6HogIV857K+5rayfOmAj+OBkXzmgKfkuqR857K+5a2QfOato+W4uOS9jXzmgKflvrR85oCn55\
        qEfOeUn+eQhnzntbblgKt85a+45q2i44KBfOe0oOadkHzmirHjgYR85oqx44GLfOaKseOBjXzmirHjgY985oqx44GRfOaKseOBk3zkvZPmtrJ8\
        5Lmz6aaWfOaBpeWeonznj43mo5J85Lit44Gg44GXfOS4reWHuuOBl3zlsL985oqc44GEfOaKnOOBkeOBquOBhHzmipzjgZHjgot85oqc44GR44\
        KMfOaOkuS+v3zniq/nj4186Iao44KJfOWMheiMjnzli4Potbd86IacfOaRqee+hXzprZTnvoV85o+J44G+fOaPieOBv3zmj4njgoB85o+J44KB\
        fOa8q+a5lnzjgIfvvZ584pev772efOKXi++9nnzil4/vvZ5844CHfnzil69+fOKXi3584pePfnzjgIfjg4Pjgq/jgrl84pev44OD44Kv44K5fO\
        KXi+ODg+OCr+OCuXzil4/jg4Pjgq/jgrk=
        """

    static let abusive = """
        44CCfOOCouODi+ODl+ODrHzjgqLjgrnjg5p844GC44G7fOOCouODm3zpmL/lkYZ844Kk44Kr44KMfOOBhOOBvuOBhOOBoXzjgqTjg57jgqTjg4\
        F844Kk44Op44Gk44GPfOOCpuOCuHzjgqbjg7zjg6h844Km44OofOOCpuODqOOCr3zjgqbjg7J844GG44KL44Gb44GIfOOCruOCueOCruOCuXzv\
        vbfvvp7vvb3vvbfvvp7vvb1844GN44Gj44Gf44Gt44GIfOOBjeOBo+OBn+OBreOBh3zjgY3jgZ/jga3jgYh844GN44Gf44Gt44GHfOaxmuOBre\
        OBiHzmsZrjga3jgYd844GN44KC44GEfOOCreODouOCpHzjgq3jg6LjgYR844KtL+ODoC/jg4F844Ks44Kk44K4fO+9tu++nu+9su+9vO++nnzj\
        gqzjgqTjgrjjg7N844Ks44KtfOOCq+OCuXzjgq3jg4Pjgrp844GN44Gh44GM44GEfOOCreODgeOCrOOCpHzjgq3jg6Djg4F844GN44KJ44GEfO\
        OCreODqeOCpHzlq4zjgYR8XuiPjCR844Kv44K9fOeznnzjgrfjg4p844K544OG44OefOOBpOOBvuOCieOBqnzjgaTjgb7jgonjgpN844OB44On\
        44OD44OR44OqfOODgeODp+ODs3zljYPjg6fjg7N844Gk44G+44KJ44GqfOOBpOOCk+OBvHzjg4Tjg7Pjg5x844ON44OI44Km44OofOOBq+OBoO\
        OBguOBgnzjg4vjg4B85LqM44OAfO++hu++gO++nnzjg5Hjg7zjg6h844OR44OofOODkeODqOOCr3zjg5Ljg4njgYR844OS44OJ44KkfF7jgbTj\
        g7wkfF7jg5Tjg7wkfOOBtuOBo+OBlXzjg5bjg4PjgrV844G244GV44GEfOODluOCteOCpHzjg5jjgqTjg4jjgrnjg5Tjg7zjg4F844Ob44OifO\
        OBvuOBrOOBkXzjg6Hjgq/jg6l844OQ44KrfOODkeOCr3zjg6DjgqvjgaTjgY986I2S44KJ44GXfOm6u+eUn+OCu+ODoeODs+ODiHzlj7Pnv7x8\
        5rGa54mpfOmdoueZveOBj+OBqnzmhbDlronlqaZ85a6z5YWQfOWkluWtl3zlp6blm7186Z+T5Zu9fOmfk+S4rXzpn5Pml6V85Z+65Zyw5aSWfO\
        awl+eLguOBhHzmsJfpgZXjgYR85YiH44Gj44GffOWIh+OBo+OBpnzmsJfmjIHjgaHmgqp86IetfOWxkXzlt6XkvZzlk6F85Zu95Lqk5pat57W2\
        fOWbveexjXzlm73jgavluLDjgox85Zu944G45biw44KMfOW3pue/vHzmrrp86aCDfOmgg+OBl3zpoIPjgZl86aCD44GbfF7lnKh85Zyo5pelfO\
        WcqOaXpeeJueaoqXzlnKjnibnkvJp85Y+C5pS/5qipfOeyvuelnueVsOW4uOiAhXzmrbvjga185rCP44GtfO++gO++i3zmrbnljJV85q2544OS\
        fOatu+WIkXzjgrfjgrHjgqR844GX44GR44GEfOWksemAn3zpmpzlrrN844K544OG44OefOWkp+adseS6nHzmlq3kuqR86YCa5ZCNfOS4remfk3\
        zmnJ3prq585b6055So5belfOWjunzlo7d85aO8fOaXpemfk3zml6XluJ1857KY552AfOWNiuWztnzlj43ml6V85Y+N5rCR5pePfOmmrOm5v3zn\
        mbrni4J855m66YGUfOactHzlo7Llm7185b6u5aaZfOS4jeW/q3zkvbXlkIh86ZaT5oqc44GRfO++ke+9uO++ke+9uHzjg6Djgq/jg6Djgq9854\
        Sh6IO9fOa8j+OCiXzmvI/jgox85paH5Y+lfOmdluWbvXzph47pg44=
        """
}
